/* DND live delivery: modern vector map + routed ETA */
(function(){
 'use strict';
 let liveMap=null,riderMarker=null,destinationMarker=null,routeLayer=null,lastRouteAt=0,destination=null,routeBusy=false;
 const $=id=>document.getElementById(id);
 const safe=s=>String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 const moneyMinutes=seconds=>{const m=Math.max(1,Math.round(Number(seconds||0)/60));return m<60?m+' min':Math.floor(m/60)+' hr '+(m%60?m%60+' min':'');};
 const riderIcon=L=>L.divIcon({className:'',html:'<div class="dnd-rider-pin">➤</div>',iconSize:[38,38],iconAnchor:[19,19]});
 const destIcon=L=>L.divIcon({className:'',html:'<div class="dnd-destination-pin"><span>●</span></div>',iconSize:[30,30],iconAnchor:[15,30]});
 async function getDestination(address){
  if(destination||!address)return destination;
  try{
   const url='https://photon.komoot.io/api/?limit=1&q='+encodeURIComponent(address+', Ado-Ekiti, Ekiti State, Nigeria');
   const res=await fetch(url,{headers:{'Accept':'application/json'}});
   if(!res.ok)return null;
   const json=await res.json(),f=json.features&&json.features[0];
   if(!f||!f.geometry||!f.geometry.coordinates)return null;
   destination={lat:Number(f.geometry.coordinates[1]),lng:Number(f.geometry.coordinates[0]),label:address};
   return destination;
  }catch(e){console.warn('DND address lookup unavailable',e);return null;}
 }
 function createMap(lat,lng){
  if(!window.L)return null;
  if(!liveMap){
   liveMap=L.map('dndRiderMap',{zoomControl:true,scrollWheelZoom:false}).setView([lat,lng],15);
   L.tileLayer('https://{s}.basemaps.cartocdn.com/light_all/{z}/{x}/{y}{r}.png',{subdomains:'abcd',maxZoom:20,attribution:'&copy; OpenStreetMap contributors &copy; CARTO'}).addTo(liveMap);
  }
  setTimeout(()=>liveMap&&liveMap.invalidateSize(),120);
  return liveMap;
 }
 async function updateRoute(lat,lng){
  if(!destination||!liveMap||routeBusy||Date.now()-lastRouteAt<60000)return;
  routeBusy=true;lastRouteAt=Date.now();
  try{
   const url='https://router.project-osrm.org/route/v1/driving/'+lng+','+lat+';'+destination.lng+','+destination.lat+'?overview=full&geometries=geojson&steps=false';
   const res=await fetch(url);if(!res.ok)throw Error('Route service unavailable');
   const json=await res.json(),r=json.routes&&json.routes[0];if(!r)throw Error('No road route found');
   if(routeLayer)routeLayer.remove();
   routeLayer=L.geoJSON(r.geometry,{style:{color:'#08734b',weight:5,opacity:.9,lineCap:'round',lineJoin:'round',dashArray:null}}).addTo(liveMap);
   const eta=$('dndEtaValue'),distance=$('dndEtaDistance'),label=$('dndEtaLabel');
   if(eta)eta.textContent=moneyMinutes(r.duration);
   if(distance)distance.textContent=(r.distance/1000).toFixed(1)+' km route';
   if(label)label.textContent='Estimated arrival';
  }catch(e){const eta=$('dndEtaValue'),distance=$('dndEtaDistance'),label=$('dndEtaLabel');if(eta)eta.textContent='Unavailable';if(distance)distance.textContent='—';if(label)label.textContent='Road route unavailable';console.warn('DND route ETA:',e);}
  finally{routeBusy=false;}
 }
 async function renderLive(data){
  const live=$('dndLiveDelivery');if(!live)return;
  if(!data||!data.assignment_id){live.innerHTML='<div class="dnd-live-head"><b>Delivery updates</b><p class="muted">Your order is waiting for a rider assignment.</p></div>';return;}
  const lat=Number(data.latitude),lng=Number(data.longitude),hasGPS=Number.isFinite(lat)&&Number.isFinite(lng);
  if(!hasGPS){live.innerHTML='<div class="dnd-live-head"><b>Delivery partner assigned</b><p class="muted">Waiting for the rider to share their live location.</p></div>';return;}
  if(!$('dndRiderMap')){
   live.innerHTML='<div class="dnd-live-head"><b>Live delivery</b><div class="dnd-eta"><div><small id="dndEtaLabel">Calculating road ETA</small><strong id="dndEtaValue">Calculating…</strong></div><div style="text-align:right"><small>Distance</small><strong id="dndEtaDistance" style="font-size:16px">—</strong></div></div></div><div id="dndRiderMap" role="img" aria-label="Live rider location and delivery route"></div><div class="dnd-map-attribution">Live rider GPS · Road route estimate · © OpenStreetMap · CARTO</div><div class="dnd-live-meta"><p><b>Rider:</b> <span id="dndRiderName"></span></p><p><b>Vehicle:</b> <span id="dndRiderVehicle"></span></p><p><b>Contact:</b> <span id="dndRiderPhone"></span></p><small id="dndGpsUpdated"></small></div>';
  }
  $('dndRiderName').textContent=data.rider_name||'DND delivery partner';
  $('dndRiderVehicle').textContent=(data.vehicle_type||'—')+' '+(data.vehicle_plate||'');
  $('dndRiderPhone').innerHTML=data.rider_phone?'<a href="tel:'+safe(data.rider_phone)+'">'+safe(data.rider_phone)+'</a>':'Not available';
  $('dndGpsUpdated').textContent='GPS updated: '+(data.location_updated_at?new Date(data.location_updated_at).toLocaleTimeString():'Just now');
  if(!destination){const eta=$('dndEtaValue'),label=$('dndEtaLabel');if(eta)eta.textContent='Unavailable';if(label)label.textContent='Delivery address could not be mapped';}
  const point=[lat,lng],map=createMap(lat,lng);if(!map)return;
  if(!riderMarker)riderMarker=L.marker(point,{icon:riderIcon(L),title:'DND delivery rider'}).addTo(map);
  else riderMarker.setLatLng(point);
  if(destination){
   const dpoint=[destination.lat,destination.lng];
   if(!destinationMarker)destinationMarker=L.marker(dpoint,{icon:destIcon(L),title:'Delivery destination'}).addTo(map);
   else destinationMarker.setLatLng(dpoint);
   if(routeLayer)map.fitBounds(routeLayer.getBounds().pad(.18),{maxZoom:16});
   else map.fitBounds(L.latLngBounds([point,dpoint]).pad(.22),{maxZoom:15});
  }else if(!destinationMarker){map.setView(point,15);}
  await updateRoute(lat,lng);
 }
 async function refresh(){
  const x=JSON.parse(localStorage.getItem('dnd_last_order')||'{}');if(!x.orderId||!x.trackingToken)return;
  const live=$('dndLiveDelivery');if(!live)return;
  try{
   const {data,error}=await supabaseClient.rpc('dnd_customer_delivery_live',{p_order_id:x.orderId,p_tracking_token:x.trackingToken});
   if(error)throw error;
   if(!data.assignment_id){live.innerHTML='<div class="dnd-live-head"><b>Live delivery</b><p class="muted">Your order is waiting for a rider assignment. DND will dispatch an available rider.</p></div>';return;}
   if(!destination&&x.deliveryAddress)await getDestination(x.deliveryAddress);
   await renderLive(data);
   const chat=$('dndDeliveryMessages');
   if(chat){const msgs=await supabaseClient.rpc('dnd_customer_delivery_messages',{p_order_id:x.orderId,p_tracking_token:x.trackingToken});if(msgs.error)chat.textContent='Chat is not available yet.';else{chat.innerHTML=(msgs.data||[]).map(m=>'<p style="padding:8px 10px;background:'+(m.sender_role==='customer'?'#edf7f1':'#fff')+';border:1px solid #e5ebe6;border-radius:10px"><b>'+safe(m.sender_role==='customer'?'You':'Rider')+'</b> · '+new Date(m.created_at).toLocaleTimeString()+'<br>'+safe(m.message)+'</p>').join('')||'No messages yet.';chat.scrollTop=chat.scrollHeight;}}
  }catch(e){console.error('DND live tracking',e);live.innerHTML='<div class="dnd-live-head"><b>Live delivery</b><p class="muted">We could not refresh tracking. Please try again shortly.</p></div>';}
 }
 const originalTrack=window.trackCustomerOrder;
 window.trackCustomerOrder=async function(){
  const id=$('trackOrderId')?.value.trim(),token=$('trackOrderToken')?.value.trim();
  const result=await originalTrack.apply(this,arguments);
  if(id&&token){
   try{
    const {data,error}=await supabaseClient.rpc('get_customer_order',{p_order_id:id,p_tracking_token:token});
    if(!error&&data){
     const old=JSON.parse(localStorage.getItem('dnd_last_order')||'{}');
     const address=data.delivery_address||data.customer_address||data.address||'';
     localStorage.setItem('dnd_last_order',JSON.stringify({orderId:id,trackingToken:token,deliveryAddress:address}));
     destination=null;lastRouteAt=0;
     if(address)await getDestination(address);
     await loadMapAssets();
     await refresh();
    }
   }catch(e){console.warn('DND destination lookup',e);}
  }
  return result;
 };
 window.refreshLiveDelivery=refresh;
 let mapAssetsPromise=null;
 function loadMapAssets(){
  if(window.L)return Promise.resolve();
  if(mapAssetsPromise)return mapAssetsPromise;
  mapAssetsPromise=new Promise((resolve,reject)=>{
   if(!document.querySelector('link[data-dnd-leaflet]')){
    const link=document.createElement('link');link.rel='stylesheet';link.href='https://unpkg.com/leaflet@1.9.4/dist/leaflet.css';link.dataset.dndLeaflet='1';document.head.appendChild(link);
   }
   const script=document.createElement('script');script.src='https://unpkg.com/leaflet@1.9.4/dist/leaflet.js';script.onload=resolve;script.onerror=()=>{mapAssetsPromise=null;reject(Error('Map library could not load'));};document.head.appendChild(script);
  });
  return mapAssetsPromise;
 }
 const originalRefresh=window.refreshLiveDelivery;
 window.refreshLiveDelivery=async()=>{if(!$('dndLiveDelivery'))return;try{await loadMapAssets();await refresh();}catch(e){console.warn('DND map unavailable',e);}};
 setInterval(()=>{const panel=$('dndLiveDelivery');const orderScreen=document.body.dataset.dndScreen==='orders';if(panel&&orderScreen&&!document.hidden&&panel.offsetParent!==null&&window.L)refresh();},20000);
})();
