"""
Traffic service using OSRM traffic annotations.
Calculates traffic delay and congestion risk factors for route segments.
"""
import requests as http_requests
import time
from typing import List, Dict, Optional, Tuple

# Cache for traffic data
_traffic_cache: Dict[str, Tuple[float, dict]] = {}
CACHE_TTL = 300  # 5 minutes


def _cache_key(origin: list, destination: list) -> str:
    return f"{origin[0]:.4f},{origin[1]:.4f}-{destination[0]:.4f},{destination[1]:.4f}"


def fetch_osrm_route_with_traffic(
    origin: list,
    destination: list,
    waypoints: list = None,
    fetch_all: bool = False
) -> list:
    """
    Fetch routes from OSRM with traffic annotations.
    Returns list of route dicts with path, segments, distance, duration, and traffic info.
    """
    # Build coordinate string
    coords = f"{origin[1]},{origin[0]}"
    if waypoints:
        for wp in waypoints:
            coords += f";{wp[1]},{wp[0]}"
    coords += f";{destination[1]},{destination[0]}"

    alt_param = "3" if fetch_all else "true"
    
    # Instruct OSRM to search aggressively (3000m radius) so abstract mathematical waypoints don't fail
    radiuses_str = ";".join(["3000"] * (2 + (len(waypoints) if waypoints else 0)))
    
    url = (
        f"http://router.project-osrm.org/route/v1/driving/{coords}"
        f"?alternatives={alt_param}&geometries=geojson&overview=full"
        f"&annotations=duration,distance,speed"
        f"&steps=true&radiuses={radiuses_str}"
    )

    try:
        response = http_requests.get(url, timeout=15)
        data = response.json()
    except Exception as e:
        print(f"OSRM request failed: {e}")
        return []

    routes = []
    for route in data.get("routes", []):
        coords_list = route["geometry"]["coordinates"]
        path = [[c[1], c[0]] for c in coords_list]

        # Extract traffic annotations from legs
        traffic_data = _extract_traffic_annotations(route)

        routes.append({
            "path": path,
            "distance_m": route["distance"],
            "duration_s": route["duration"],
            "traffic": traffic_data,
            "legs": route.get("legs", []),
        })

    return routes


def _extract_traffic_annotations(route: dict) -> dict:
    """Extract traffic annotations from OSRM route response."""
    speeds = []
    durations = []
    distances = []

    for leg in route.get("legs", []):
        annotation = leg.get("annotation", {})
        speeds.extend(annotation.get("speed", []))
        durations.extend(annotation.get("duration", []))
        distances.extend(annotation.get("distance", []))

    if not speeds:
        return {
            "avg_speed_kmh": 0,
            "congestion_factor": 0.0,
            "segments_count": 0,
            "slow_segments": 0,
        }

    avg_speed = sum(speeds) / len(speeds) * 3.6  # Convert m/s to km/h
    
    # Count slow segments (below 20 km/h = congested)
    slow_count = sum(1 for s in speeds if s * 3.6 < 20)
    very_slow_count = sum(1 for s in speeds if s * 3.6 < 10)

    return {
        "avg_speed_kmh": round(avg_speed, 1),
        "congestion_factor": round(calculate_traffic_risk(speeds), 4),
        "segments_count": len(speeds),
        "slow_segments": slow_count,
        "very_slow_segments": very_slow_count,
    }


def calculate_traffic_risk(speeds: list) -> float:
    """
    Calculate traffic risk factor (0.0 - 1.0) from segment speeds.
    Higher risk = more congestion / slower speeds.
    """
    if not speeds:
        return 0.1

    # Convert to km/h
    speeds_kmh = [s * 3.6 for s in speeds]
    avg_speed = sum(speeds_kmh) / len(speeds_kmh)

    # Base risk from average speed
    if avg_speed < 10:
        base_risk = 0.4
    elif avg_speed < 20:
        base_risk = 0.3
    elif avg_speed < 30:
        base_risk = 0.2
    elif avg_speed < 50:
        base_risk = 0.1
    else:
        base_risk = 0.02

    # Additional risk from variance (stop-and-go traffic)
    if len(speeds_kmh) > 1:
        mean = sum(speeds_kmh) / len(speeds_kmh)
        variance = sum((s - mean) ** 2 for s in speeds_kmh) / len(speeds_kmh)
        std_dev = variance ** 0.5
        variance_risk = min(0.15, std_dev / 100)
    else:
        variance_risk = 0

    # Congestion proportion risk
    slow_ratio = sum(1 for s in speeds_kmh if s < 15) / len(speeds_kmh) if speeds_kmh else 0
    congestion_risk = slow_ratio * 0.2

    total = min(1.0, base_risk + variance_risk + congestion_risk)
    return round(total, 4)


def get_time_of_day_factor() -> dict:
    """
    Calculate time-of-day risk factor.
    Night operations are riskier; dawn/dusk have moderate risk.
    """
    import datetime
    hour = datetime.datetime.now().hour

    if 22 <= hour or hour < 5:
        # Night: highest risk
        return {"factor": 0.25, "period": "night", "description": "Night operations - reduced visibility"}
    elif 5 <= hour < 7 or 17 <= hour < 19:
        # Dawn/Dusk: moderate risk
        return {"factor": 0.12, "period": "dawn_dusk", "description": "Dawn/Dusk - transitional lighting"}
    elif 7 <= hour < 9 or 16 <= hour < 17:
        # Rush hour: traffic risk
        return {"factor": 0.08, "period": "rush_hour", "description": "Rush hour - heavy traffic expected"}
    else:
        # Daytime: lowest risk
        return {"factor": 0.02, "period": "daytime", "description": "Daytime - optimal conditions"}
