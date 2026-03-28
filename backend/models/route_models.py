from pydantic import BaseModel
from typing import List, Optional
from enum import Enum

class VehicleType(str, Enum):
    motorcycle = "motorcycle"
    truck = "truck"
    APC = "APC"
    tank = "tank"
    artillery = "artillery"

class RouteRequest(BaseModel):
    origin: List[float]
    destination: List[float]
    waypoints: Optional[List[List[float]]] = None
    k: int = 3
    vehicle_type: Optional[VehicleType] = VehicleType.truck
    convoy_composition: Optional[dict] = None
    risk_multiplier: Optional[float] = 1.0
    origin_name: Optional[str] = None
    destination_name: Optional[str] = None
    use_uav_data: Optional[bool] = False
    fetch_all_routes: Optional[bool] = False
