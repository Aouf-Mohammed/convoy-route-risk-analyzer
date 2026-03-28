import requests as http_requests

def fetch_osrm_route_with_traffic(origin, destination, waypoints=None, fetch_all=False):
    coords = f"{origin[1]},{origin[0]}"
    if waypoints:
        for wp in waypoints:
            coords += f";{wp[1]},{wp[0]}"
    coords += f";{destination[1]},{destination[0]}"
    
    alt_param = "3" if fetch_all else "true"
    radiuses_str = ";".join(["3000"] * (2 + (len(waypoints) if waypoints else 0)))
    url = f"http://router.project-osrm.org/route/v1/driving/{coords}?alternatives={alt_param}&radiuses={radiuses_str}"
    print(url)
    try:
        response = http_requests.get(url, timeout=15)
        data = response.json()
        print(data.get("code"))
        return data.get("routes", [])
    except Exception as e:
        print(e)
        return []

o = [12.9716, 77.5946]
d = [13.0827, 80.2707]
import math
dx, dy = d[1] - o[1], d[0] - o[0]
l = math.hypot(dx, dy) or 1
nx, ny = -dy/l, dx/l
offset = 0.08
mid_lat, mid_lon = (o[0] + d[0]) / 2, (o[1] + d[1]) / 2
wp_left = [mid_lat + ny * offset, mid_lon + nx * offset]

print("wp left:", wp_left)
r = fetch_osrm_route_with_traffic(o, d, [wp_left], True)
print("Returned:", len(r))
