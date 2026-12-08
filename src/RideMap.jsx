import React, {useEffect} from 'react';
import {MapContainer,TileLayer,Marker,Polyline,useMapEvents} from 'react-leaflet';
import L from 'leaflet';
import 'leaflet/dist/leaflet.css';

const pickupIcon=L.divIcon({className:'ride-pin pickup-pin',html:'<span>🚩</span>',iconSize:[34,34],iconAnchor:[17,30]});
const dropIcon=L.divIcon({className:'ride-pin drop-pin',html:'<span>🏁</span>',iconSize:[34,34],iconAnchor:[17,30]});
function ClickHandler({mode,onPick}){useMapEvents({click(e){onPick(mode,e.latlng)}});return null}
function Recenter({center}){const map=useMapEvents({});useEffect(()=>{if(center)map.setView(center,15) },[center]);return null}
export default function RideMap({pickup,destination,mode,onPick}){
 const center=pickup||destination||[28.5,30.8];
 return <div className="ride-map-wrap"><div className="ride-map-help">اضغط على الخريطة لتحديد {mode==='pickup'?'مكان الركوب':'مكان النزول'}، ويمكنك التبديل بين النقطتين من الأزرار. الخريطة لتحديد الموقع بدقة، والسعر ثابت حسب المناطق التي تختارها</div><MapContainer center={center} zoom={13} scrollWheelZoom className="ride-map"><TileLayer attribution='&copy; OpenStreetMap' url="https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png"/><ClickHandler mode={mode} onPick={onPick}/><Recenter center={center}/>{pickup&&<Marker position={pickup} icon={pickupIcon}/ >}{destination&&<Marker position={destination} icon={dropIcon}/ >}{pickup&&destination&&<Polyline positions={[pickup,destination]} pathOptions={{color:'#0f766e',weight:4,dashArray:'8 8'}}/>}</MapContainer><div className="ride-map-legend"><span>🚩 الركوب {pickup?'✓':'لم يحدد'}</span><span>🏁 النزول {destination?'✓':'لم يحدد'}</span></div></div>
}
