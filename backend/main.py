from fastapi import FastAPI, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from db.database import supabase
from models.route_models import RouteRequest
from services.weather_service import fetch_weather, calculate_weather_risk, fetch_route_weather
from services.traffic_service import (
    fetch_osrm_route_with_traffic,
    calculate_traffic_risk,
    get_time_of_day_factor,
)
import requests as http_requests
import sqlite3
import random
import json
from typing import List
from datetime import datetime

app = FastAPI()

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

SPEED_MAP = {
    "motorcycle": 60, "truck": 40,
    "APC": 30, "tank": 20, "artillery": 25
}

VEHICLE_FALLBACK = {
    "motorcycle": {"max_road_width": 2.0, "max_bridge_load": 1.0,  "max_weight": 0.3},
    "truck":      {"max_road_width": 3.5, "max_bridge_load": 20.0, "max_weight": 15.0},
    "APC":        {"max_road_width": 4.0, "max_bridge_load": 30.0, "max_weight": 25.0},
    "tank":       {"max_road_width": 5.0, "max_bridge_load": 60.0, "max_weight": 55.0},
    "artillery":  {"max_road_width": 4.5, "max_bridge_load": 40.0, "max_weight": 35.0},
}


# ─── WebSocket Manager ──────────────────────────────────────────────
class ConnectionManager:
    def __init__(self):
        self.active_connections: List[WebSocket] = []

    async def connect(self, websocket: WebSocket):
        await websocket.accept()
        self.active_connections.append(websocket)

    def disconnect(self, websocket: WebSocket):
        self.active_connections.remove(websocket)

    async def broadcast(self, message: dict):
        for connection in self.active_connections:
            try:
                await connection.send_json(message)
            except Exception:
                pass

manager = ConnectionManager()


@app.websocket("/ws/risk-updates")
async def websocket_endpoint(websocket: WebSocket):
    await manager.connect(websocket)
    try:
        while True:
            data = await websocket.receive_json()
            await manager.broadcast({
                "type": "risk_update",
                "route_id": data.get("route_id"),
                "risk_score": data.get("risk_score"),
                "message": f"Route {data.get('route_id')} risk updated"
            })
    except WebSocketDisconnect:
        manager.disconnect(websocket)


# ─── Health & Meta ───────────────────────────────────────────────────
@app.get("/health")
def health_check():
    return {"status": "online", "project": "Convoy Risk Analyzer"}

@app.get("/")
def default_check():
    return {"message": "Welcome to Convoy Risk Analyzer"}

@app.get("/db-test")
def db_test():
    response = supabase.table("users").select("*").execute()
    return {"connected": True, "data": response.data}


# ─── Vehicle Constraints ────────────────────────────────────────────
async def get_vehicle_constraints(vehicle_type: str):
    try:
        response = supabase.table("vehicles") \
            .select("*") \
            .eq("type", vehicle_type) \
            .limit(1) \
            .execute()
        if response.data:
            v = response.data[0]
            return {
                "max_road_width": v["min_road_width_metres"],
                "max_bridge_load": v["max_bridge_load_tonnes"],
                "max_weight": v["max_weight_tonnes"],
            }
    except Exception as e:
        print(f"Vehicle fetch failed: {e}")
    return VEHICLE_FALLBACK.get(vehicle_type, VEHICLE_FALLBACK["truck"])


# ─── Risk Scoring from Local DB ─────────────────────────────────────
def get_bulk_risks(points):
    if not points:
        return []
    try:
        conn = sqlite3.connect("convoy_risk.db")
        cursor = conn.cursor()
    except Exception:
        # If SQLite DB not available, generate synthetic risks
        return [round(random.uniform(0.1, 0.6), 4) for _ in range(len(points) - 1)]

    risks = []
    last_risk = 0.3
    for i in range(len(points) - 1):
        if i % 10 == 0:
            lat = points[i][0]
            lon = points[i][1]
            cursor.execute("""
                SELECT composite_risk_score FROM road_arcs
                WHERE start_lat BETWEEN ? AND ?
                AND start_lon BETWEEN ? AND ?
                LIMIT 1
            """, (lat - 0.05, lat + 0.05, lon - 0.05, lon + 0.05))
            row = cursor.fetchone()
            base = row[0] if row else 0.4
            last_risk = round(min(1.0, max(0.01, base + random.uniform(-0.25, 0.25))), 4)
        risks.append(last_risk)
    conn.close()
    return risks


def get_historical_ambush_risk(points: list) -> float:
    """Calculate synthetic historical ambush risk using geographic hashing."""
    import hashlib
    if not points:
        return 0.1
    
    total_risk = 0
    # Simulate a hotspot grid of ~1km squares
    for lat, lon in points:
        grid_lat = round(lat, 2)
        grid_lon = round(lon, 2)
        geo_hash = hashlib.md5(f"{grid_lat},{grid_lon}".encode()).hexdigest()
        hash_val = int(geo_hash[:4], 16)
        
        # 15% chance of being in a historical hostile hotspot
        if hash_val < 3276:
            risk = 0.8
        elif hash_val < 9830:
            risk = 0.4
        else:
            risk = 0.05 + (hash_val % 10) / 100.0
        total_risk += risk
        
    return total_risk / len(points)



# ─── Weather Endpoint ────────────────────────────────────────────────
@app.get("/weather/{lat}/{lon}")
async def get_weather(lat: float, lon: float):
    """Get current weather conditions for a location."""
    weather = fetch_weather(lat, lon)
    risk = calculate_weather_risk(weather)
    return {
        "weather": weather,
        "risk": risk,
    }


# ─── Geocoding Proxy (avoids CORS issues from frontend) ─────────────
@app.get("/geocode/search")
async def geocode_search(q: str, limit: int = 5):
    """
    Forward geocoding via Nominatim.
    Search for places by name and return coordinates.
    """
    try:
        url = f"https://nominatim.openstreetmap.org/search"
        params = {
            "q": q,
            "format": "json",
            "limit": limit,
            "addressdetails": 1,
        }
        headers = {"User-Agent": "ConvoyRiskAnalyzer/1.0"}
        response = http_requests.get(url, params=params, headers=headers, timeout=5)
        results = response.json()
        places = []
        for r in results:
            places.append({
                "name": r.get("display_name", ""),
                "lat": float(r["lat"]),
                "lon": float(r["lon"]),
                "type": r.get("type", ""),
                "importance": r.get("importance", 0),
            })
        return {"places": places}
    except Exception as e:
        return {"places": [], "error": str(e)}


@app.get("/geocode/reverse")
async def geocode_reverse(lat: float, lon: float):
    """
    Reverse geocoding via Nominatim.
    Get place name from coordinates.
    """
    try:
        url = f"https://nominatim.openstreetmap.org/reverse"
        params = {
            "lat": lat,
            "lon": lon,
            "format": "json",
        }
        headers = {"User-Agent": "ConvoyRiskAnalyzer/1.0"}
        response = http_requests.get(url, params=params, headers=headers, timeout=5)
        data = response.json()
        return {
            "name": data.get("display_name", f"{lat}, {lon}"),
            "lat": lat,
            "lon": lon,
        }
    except Exception as e:
        return {"name": f"{lat}, {lon}", "lat": lat, "lon": lon, "error": str(e)}


# ─── Route History ──────────────────────────────────────────────────
@app.get("/routes/history")
async def get_route_history(limit: int = 20):
    """Get recent route analyses from the database."""
    try:
        response = supabase.table("route_analyses") \
            .select("*") \
            .order("created_at", desc=True) \
            .limit(limit) \
            .execute()
        return {"analyses": response.data}
    except Exception as e:
        return {"analyses": [], "error": str(e)}


@app.get("/routes/{analysis_id}/paths")
async def get_route_paths(analysis_id: str):
    """Get all route paths for a specific analysis."""
    try:
        response = supabase.table("route_paths") \
            .select("*") \
            .eq("analysis_id", analysis_id) \
            .order("route_index") \
            .execute()
        return {"paths": response.data}
    except Exception as e:
        return {"paths": [], "error": str(e)}


# ─── Main Route Planning ────────────────────────────────────────────
@app.post("/route/plan")
async def plan_route(request: RouteRequest):
    vehicle = request.vehicle_type or "truck"
    constraints = await get_vehicle_constraints(vehicle)
    speed = SPEED_MAP.get(vehicle, 40)
    waypoints = request.waypoints or []

    # 1. Fetch routes from OSRM (with traffic annotations)
    osrm_routes = fetch_osrm_route_with_traffic(
        request.origin, request.destination, waypoints, fetch_all=request.fetch_all_routes
    )
    
    if request.fetch_all_routes:
        import math
        o_lat, o_lon = request.origin[0], request.origin[1]
        d_lat, d_lon = request.destination[0], request.destination[1]
        
        dx, dy = d_lon - o_lon, d_lat - o_lat
        l = math.hypot(dx, dy) or 1
        nx, ny = -dy/l, dx/l  # Normal vector
        
        offset = 0.08  # ~8km lateral shift
        mid_lat, mid_lon = (o_lat + d_lat) / 2, (o_lon + d_lon) / 2
        
        wp_left = [mid_lat + ny * offset, mid_lon + nx * offset]
        wp_right = [mid_lat - ny * offset, mid_lon - nx * offset]
        
        routes_left = fetch_osrm_route_with_traffic(request.origin, request.destination, waypoints + [wp_left], fetch_all=True)
        routes_right = fetch_osrm_route_with_traffic(request.origin, request.destination, waypoints + [wp_right], fetch_all=True)
        
        osrm_routes.extend(routes_left)
        osrm_routes.extend(routes_right)

    if not osrm_routes:
        return {"routes": [], "total_found": 0, "error": "No routes found"}

    # 2. Fetch weather data along the route
    sample_path = osrm_routes[0]["path"] if osrm_routes else []
    route_weather = fetch_route_weather(sample_path)
    weather_risk = route_weather.get("avg_risk", 0.0)

    # 3. Get time-of-day factor
    tod_info = get_time_of_day_factor()
    tod_risk = tod_info["factor"]

    # 4. Build route results
    results = []
    for i, route in enumerate(osrm_routes):
        # Get terrain risks per segment
        risks = get_bulk_risks(route["path"])
        segments = []
        for j in range(len(route["path"]) - 1):
            risk_val = risks[j] if j < len(risks) else 0.3
            segments.append({
                "start": route["path"][j],
                "end": route["path"][j + 1],
                "risk": risk_val,
            })
        # Generate local detours for high-risk segments (>= 0.2)
        local_detours = []
        import math
        high_risk_chunks, current_chunk = [], []
        for seg in segments:
            if seg["risk"] >= 0.2:
                current_chunk.append(seg)
            else:
                if len(current_chunk) >= 2:
                    high_risk_chunks.append(current_chunk)
                current_chunk = []
        if len(current_chunk) >= 2:
            high_risk_chunks.append(current_chunk)

        import requests as http_requests
        max_detours = 2 if request.fetch_all_routes else 10
        for chunk in high_risk_chunks[:max_detours]: # Limit detours to prevent rate limiting
            avg_risk = sum(s["risk"] for s in chunk) / len(chunk)
            detour_risk = max(0.01, avg_risk - 0.2)  # theoretical reduced risk
            
            start_coord = chunk[0]["start"]
            end_coord = chunk[-1]["end"]

            lon1, lat1 = start_coord[1], start_coord[0]
            lon2, lat2 = end_coord[1], end_coord[0]
            url = f"http://router.project-osrm.org/route/v1/driving/{lon1},{lat1};{lon2},{lat2}?alternatives=true&geometries=geojson&overview=full"
            
            detour_nodes = []
            try:
                resp = http_requests.get(url, timeout=3)
                if resp.status_code == 200:
                    d_data = resp.json()
                    routes_list = d_data.get("routes", [])
                    if len(routes_list) > 1:
                        alt_coords = routes_list[1]["geometry"]["coordinates"]
                        detour_nodes = [[c[1], c[0]] for c in alt_coords]
                    elif len(routes_list) == 1:
                         # fallback to primary if only 1 exists, but might overlap
                         # we will just not draw a detour if no alternative physically exists
                         pass
            except Exception as e:
                print(f"Detour OSRM fetch failed: {e}")

            if detour_nodes:
                local_detours.append({
                    "path": detour_nodes,
                    "original_avg_risk": avg_risk,
                    "detour_avg_risk": detour_risk
                })


        # Composite safety calculation
        terrain_risks = [s["risk"] for s in segments] if segments else [0.3]
        avg_terrain = sum(terrain_risks) / len(terrain_risks)

        # Traffic risk from OSRM annotations
        traffic_risk = route.get("traffic", {}).get("congestion_factor", 0.05)

        # Historical & UAV Risk calculation
        historic_risk = get_historical_ambush_risk(route["path"])
        applied_historic_risk = historic_risk
        uav_impact = 0.0
        uav_status = "inactive"
        
        if request.use_uav_data:
            uav_status = "active"
            reduced_risk = historic_risk * 0.70  # Standard benefit: clears fog of war (30% safer)
            
            import hashlib
            r_hash = int(hashlib.md5(f"{avg_terrain},{len(segments)}".encode()).hexdigest()[:4], 16)
            
            # 10% chance UAV spots active hostiles on this route
            if r_hash < 6553:
                reduced_risk += 0.3
                uav_impact = 0.3
                uav_status = "hostiles_spotted"
            else:
                uav_impact = -0.3 * historic_risk
                uav_status = "route_cleared"
                
            applied_historic_risk = min(1.0, max(0.01, reduced_risk))
            uav_impact = round(uav_impact, 4)

        # Composite risk = weighted sum of all factors
        composite_risk = (
            avg_terrain * 0.25 +             # Terrain/road: 25%
            weather_risk * 0.20 +            # Weather: 20%
            traffic_risk * 0.15 +            # Traffic: 15%
            tod_risk * 0.10 +                # Time of day: 10%
            applied_historic_risk * 0.30     # Historical/UAV Ambush: 30%
        )

        # Add route-index penalty for alternatives (they're usually less optimal)
        composite_risk += i * 0.05

        safety = max(0.01, min(0.99, 1.0 - composite_risk))
        adjusted_duration = route["duration_s"] * (40 / speed)

        result = {
            "path": route["path"],
            "segments": segments,
            "local_detours": local_detours,
            "safety_probability": round(safety, 4),
            "safety_percentage": f"{round(safety * 100, 2)}%",
            "distance_km": round(route["distance_m"] / 1000, 1),
            "duration_hrs": round(adjusted_duration / 3600, 1),
            "vehicle_type": vehicle,
            "constraints": constraints,
            "risk_breakdown": {
                "terrain": round(avg_terrain, 4),
                "weather": round(weather_risk, 4),
                "traffic": round(traffic_risk, 4),
                "time_of_day": round(tod_risk, 4),
                "historical_threat": round(historic_risk, 4),
                "uav_intel": uav_impact,
                "composite": round(composite_risk, 4),
            },
            "uav_status": uav_status,
            "traffic_info": route.get("traffic", {}),
            "weather_info": {
                "origin": route_weather.get("origin"),
                "destination": route_weather.get("destination"),
            },
            "time_of_day": tod_info,
        }
        results.append(result)

        # Broadcast via WebSocket
        await manager.broadcast({
            "type": "route_computed",
            "route_id": i,
            "safety": result["safety_percentage"],
            "distance_km": result["distance_km"],
            "vehicle_type": vehicle,
            "risk_breakdown": result["risk_breakdown"],
        })

    # Sort by safety (best first)
    results.sort(key=lambda r: r["safety_probability"], reverse=True)

    # 5. Save to Supabase
    analysis_id = None
    try:
        analysis_data = {
            "origin_lat": request.origin[0],
            "origin_lon": request.origin[1],
            "destination_lat": request.destination[0],
            "destination_lon": request.destination[1],
            "origin_name": request.origin_name,
            "destination_name": request.destination_name,
            "waypoints": json.dumps(waypoints) if waypoints else "[]",
            "vehicle_type": vehicle,
            "convoy_composition": json.dumps(request.convoy_composition) if request.convoy_composition else "{}",
            "risk_multiplier": request.risk_multiplier or 1.0,
            "total_routes_found": len(results),
            "best_safety_score": results[0]["safety_probability"] if results else None,
            "weather_conditions": json.dumps({
                "avg_risk": weather_risk,
                "origin": route_weather.get("origin"),
                "destination": route_weather.get("destination"),
            }, default=str),
        }
        analysis_response = supabase.table("route_analyses").insert(analysis_data).execute()
        if analysis_response.data:
            analysis_id = analysis_response.data[0]["id"]

            # Save individual route paths
            for idx, route_result in enumerate(results):
                path_data = {
                    "analysis_id": analysis_id,
                    "route_index": idx,
                    "path": json.dumps(route_result["path"][:100]),  # Limit path size
                    "segments": json.dumps(route_result["segments"][:50]),  # Limit segments
                    "safety_probability": route_result["safety_probability"],
                    "safety_percentage": route_result["safety_percentage"],
                    "distance_km": route_result["distance_km"],
                    "duration_hrs": route_result["duration_hrs"],
                    "weather_risk_factor": route_result["risk_breakdown"]["weather"],
                    "traffic_risk_factor": route_result["risk_breakdown"]["traffic"],
                    "composite_risk_score": route_result["risk_breakdown"]["composite"],
                    "risk_breakdown": json.dumps(route_result["risk_breakdown"]),
                }
                supabase.table("route_paths").insert(path_data).execute()
    except Exception as e:
        print(f"Database save failed: {e}")

    # 6. Save audit log
    try:
        supabase.table("audit_logs").insert({
            "action_type": "route_planned",
            "metadata": json.dumps({
                "origin": request.origin,
                "destination": request.destination,
                "origin_name": request.origin_name,
                "destination_name": request.destination_name,
                "waypoints_count": len(waypoints),
                "vehicle_type": vehicle,
                "best_safety": results[0]["safety_percentage"] if results else "N/A",
                "distance_km": results[0]["distance_km"] if results else 0,
                "total_routes": len(results),
                "weather_risk": weather_risk,
                "analysis_id": analysis_id,
            }, default=str),
        }).execute()
    except Exception as e:
        print(f"Audit log failed: {e}")

    return {
        "routes": results,
        "total_found": len(results),
        "analysis_id": analysis_id,
        "weather_summary": {
            "avg_risk": weather_risk,
            "conditions": route_weather,
        },
        "time_of_day": tod_info,
    }
