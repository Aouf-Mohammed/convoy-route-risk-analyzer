"""
Real-time weather service using OpenWeatherMap API.
Fetches current weather conditions and calculates risk factors.
"""
import os
import time
import requests
from typing import Dict, Optional, Tuple

# Simple in-memory cache: key = (rounded_lat, rounded_lon) -> (timestamp, data)
_weather_cache: Dict[Tuple[float, float], Tuple[float, dict]] = {}
CACHE_TTL = 600  # 10 minutes


def _get_cache_key(lat: float, lon: float) -> Tuple[float, float]:
    """Round coords to 2 decimals for cache aggregation (~1km precision)."""
    return (round(lat, 2), round(lon, 2))


def fetch_weather(lat: float, lon: float) -> Optional[dict]:
    """
    Fetch current weather from OpenWeatherMap for given coordinates.
    Returns raw weather data dict or None on failure.
    """
    api_key = os.getenv("OPENWEATHERMAP_API_KEY", "")
    if not api_key:
        # Return simulated weather if no API key
        return _simulate_weather(lat, lon)

    cache_key = _get_cache_key(lat, lon)
    now = time.time()

    # Check cache
    if cache_key in _weather_cache:
        cached_time, cached_data = _weather_cache[cache_key]
        if now - cached_time < CACHE_TTL:
            return cached_data

    try:
        url = (
            f"https://api.openweathermap.org/data/2.5/weather"
            f"?lat={lat}&lon={lon}&appid={api_key}&units=metric"
        )
        response = requests.get(url, timeout=5)
        if response.status_code == 200:
            data = response.json()
            result = {
                "temperature": data["main"]["temp"],
                "humidity": data["main"]["humidity"],
                "wind_speed": data["wind"]["speed"],
                "visibility": data.get("visibility", 10000),
                "weather_main": data["weather"][0]["main"] if data.get("weather") else "Clear",
                "weather_description": data["weather"][0]["description"] if data.get("weather") else "clear sky",
                "clouds": data.get("clouds", {}).get("all", 0),
                "rain_1h": data.get("rain", {}).get("1h", 0),
                "snow_1h": data.get("snow", {}).get("1h", 0),
                "lat": lat,
                "lon": lon,
            }
            _weather_cache[cache_key] = (now, result)
            return result
        else:
            print(f"Weather API error: {response.status_code}")
            return _simulate_weather(lat, lon)
    except Exception as e:
        print(f"Weather fetch failed: {e}")
        return _simulate_weather(lat, lon)


def _simulate_weather(lat: float, lon: float) -> dict:
    """
    Simulate weather data when no API key is available.
    Uses deterministic values based on coordinates for consistency.
    """
    import hashlib
    seed = int(hashlib.md5(f"{lat:.2f},{lon:.2f}".encode()).hexdigest()[:8], 16)
    
    conditions = ["Clear", "Clouds", "Rain", "Drizzle", "Mist", "Fog", "Thunderstorm"]
    condition = conditions[seed % len(conditions)]
    
    temp = 15 + (seed % 30)  # 15-45°C
    humidity = 30 + (seed % 60)  # 30-90%
    wind = (seed % 20) + 1  # 1-20 m/s
    visibility = 1000 + (seed % 9000)  # 1-10km
    rain = (seed % 10) * 0.5 if condition in ["Rain", "Thunderstorm", "Drizzle"] else 0

    return {
        "temperature": temp,
        "humidity": humidity,
        "wind_speed": wind,
        "visibility": visibility,
        "weather_main": condition,
        "weather_description": condition.lower(),
        "clouds": seed % 100,
        "rain_1h": rain,
        "snow_1h": 0,
        "lat": lat,
        "lon": lon,
        "simulated": True,
    }


def calculate_weather_risk(weather: dict) -> dict:
    """
    Calculate a weather risk factor (0.0 to 1.0) from weather conditions.
    Returns breakdown of individual risk components.
    """
    if not weather:
        return {"total": 0.1, "visibility": 0, "precipitation": 0, "wind": 0, "condition": 0}

    # Visibility risk (0 - 0.3)
    vis = weather.get("visibility", 10000)
    if vis < 500:
        vis_risk = 0.3
    elif vis < 1000:
        vis_risk = 0.25
    elif vis < 3000:
        vis_risk = 0.15
    elif vis < 5000:
        vis_risk = 0.08
    else:
        vis_risk = 0.0

    # Precipitation risk (0 - 0.3)
    rain = weather.get("rain_1h", 0)
    snow = weather.get("snow_1h", 0)
    precip = rain + snow
    if precip > 10:
        precip_risk = 0.3
    elif precip > 5:
        precip_risk = 0.2
    elif precip > 2:
        precip_risk = 0.12
    elif precip > 0:
        precip_risk = 0.05
    else:
        precip_risk = 0.0

    # Wind risk (0 - 0.2)
    wind = weather.get("wind_speed", 0)
    if wind > 20:
        wind_risk = 0.2
    elif wind > 15:
        wind_risk = 0.15
    elif wind > 10:
        wind_risk = 0.08
    elif wind > 5:
        wind_risk = 0.03
    else:
        wind_risk = 0.0

    # Condition-based risk (0 - 0.2)
    condition = weather.get("weather_main", "Clear")
    condition_risk_map = {
        "Thunderstorm": 0.2,
        "Tornado": 0.2,
        "Squall": 0.18,
        "Snow": 0.15,
        "Rain": 0.1,
        "Drizzle": 0.05,
        "Fog": 0.12,
        "Mist": 0.06,
        "Haze": 0.04,
        "Dust": 0.08,
        "Sand": 0.1,
        "Clouds": 0.01,
        "Clear": 0.0,
    }
    cond_risk = condition_risk_map.get(condition, 0.05)

    total = min(1.0, vis_risk + precip_risk + wind_risk + cond_risk)

    return {
        "total": round(total, 4),
        "visibility": round(vis_risk, 4),
        "precipitation": round(precip_risk, 4),
        "wind": round(wind_risk, 4),
        "condition": round(cond_risk, 4),
        "weather_main": condition,
        "temperature": weather.get("temperature", 0),
    }


def fetch_route_weather(points: list) -> dict:
    """
    Fetch weather at key points along a route.
    Samples weather at origin, midpoint, and destination to avoid rate limits.
    """
    if not points or len(points) < 2:
        return {"origin": None, "midpoint": None, "destination": None, "avg_risk": 0.1}

    origin = points[0]
    destination = points[-1]
    midpoint = points[len(points) // 2]

    origin_weather = fetch_weather(origin[0], origin[1])
    mid_weather = fetch_weather(midpoint[0], midpoint[1])
    dest_weather = fetch_weather(destination[0], destination[1])

    origin_risk = calculate_weather_risk(origin_weather)
    mid_risk = calculate_weather_risk(mid_weather)
    dest_risk = calculate_weather_risk(dest_weather)

    avg_risk = (origin_risk["total"] + mid_risk["total"] + dest_risk["total"]) / 3

    return {
        "origin": {**origin_weather, "risk": origin_risk} if origin_weather else None,
        "midpoint": {**mid_weather, "risk": mid_risk} if mid_weather else None,
        "destination": {**dest_weather, "risk": dest_risk} if dest_weather else None,
        "avg_risk": round(avg_risk, 4),
    }
