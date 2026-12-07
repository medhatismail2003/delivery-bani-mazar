import React, { useEffect, useMemo, useState } from "react";
import { supabase, isConfigured } from "./supabase";
import RideMap from "./RideMap.jsx";
import { ShoppingBag, Store, ShieldCheck, LogIn, LogOut, Plus, Search, MapPin, Package, ClipboardList, Check, X, RefreshCw, Menu } from "lucide-react";

const money = n => `${Number(n || 0).toLocaleString("ar-EG")} ج.م`;
const categories = ["الكل","سوبر ماركت","مطاعم","عطارة","خضار وفاكهة","مخبوزات","أخرى"];
const statusLabels = {new:"جديد",accepted:"تم القبول",preparing:"قيد التجهيز",on_the_way:"في الطريق",delivered:"تم التوصيل",cancelled:"ملغي"};
const statusOptions = ["accepted","preparing","on_the_way","delivered","cancelled"];

export default function App() {
  const [session,setSession] = useState(null);
  const [profile,setProfile] = useState(null);
  const [tab,setTab] = useState("home");
  const [stores,setStores] = useState([]);
  const [products,setProducts] = useState([]);
  const [orders,setOrders] = useState([]);
  const [cart,setCart] = useState([]);
  const [selectedStore,setSelectedStore] = useState(null);
  const [category,setCategory] = useState("الكل");
  const [search,setSearch] = useState("");
  const [busy,setBusy] = useState(false);
  const [notice,setNotice] = useState("");
  const [authMode,setAuthMode] = useState("login");
  const [selectedRole,setSelectedRole] = useState("customer");
  const [auth,setAuth] = useState({email:"",password:"",name:"",phone:""});
  const [storeForm,setStoreForm] = useState({name:"",category:"سوبر ماركت",phone:"",address:"",description:"",logo_url:""});
  const [productForm,setProductForm] = useState({name:"",price:"",unit:"قطعة",description:"",image_url:""});
  const [checkout,setCheckout] = useState({phone:"",address:"",notes:"",payment_method:"cash"});
  const [adminStores,setAdminStores] = useState([]);
  const [courierApps,setCourierApps] = useState([]);
  const [couriers,setCouriers] = useState([]);
  const [courierForm,setCourierForm] = useState({phone:"",vehicle:"دراجة"});
  const [rideForm,setRideForm] = useState({vehicle_type:"tuk_tuk",pickup_address:"موقعي الحالي",destination_address:"",pickup_lat:null,pickup_lng:null,destination_lat:null,destination_lng:null});
  const [ridePricing,setRidePricing] = useState({tuk_tuk_per_km:"",motorcycle_per_km:"",tuk_tuk_minimum:"",motorcycle_minimum:""});
  const [rideQuote,setRideQuote] = useState(null);
  const [myRides,setMyRides] = useState([]);
  const [courierRides,setCourierRides] = useState([]);
  const [ridePickMode,setRidePickMode] = useState("pickup");


  const say = msg => { setNotice(msg); window.setTimeout(()=>setNotice(""),4500); };

  async function uploadImage(file, folder) {
    if (!file || !session?.user?.id) throw new Error("سجّل الدخول أولًا لرفع الصورة");
    if (!file.type?.startsWith("image/")) throw new Error("اختار ملف صورة فقط");
    if (file.size > 5 * 1024 * 1024) throw new Error("حجم الصورة لازم يكون أقل من 5 ميجابايت");
    const ext = (file.name.split(".").pop() || "jpg").toLowerCase().replace(/[^a-z0-9]/g, "") || "jpg";
    const path = `${session.user.id}/${folder}-${crypto.randomUUID()}.${ext}`;
    const {error} = await supabase.storage.from("delivery-images").upload(path,file,{upsert:false,contentType:file.type});
    if (error) throw error;
    return supabase.storage.from("delivery-images").getPublicUrl(path).data.publicUrl;
  }

  async function handleImageUpload(file, folder, setter, field) {
    if (!file) return;
    setBusy(true);
    try { const url = await uploadImage(file,folder); setter(prev=>({...prev,[field]:url})); say("تم رفع الصورة بنجاح"); }
    catch(e) { say("تعذر رفع الصورة: " + e.message); }
    finally { setBusy(false); }
  }

  useEffect(() => {
    if (!isConfigured) return;
    supabase.auth.getSession().then(({data}) => setSession(data.session));
    const {data:{subscription}} = supabase.auth.onAuthStateChange((_event,s) => setSession(s));
    return () => subscription.unsubscribe();
  }, []);

  useEffect(() => {
    if (!isConfigured) return;
    if (!session?.user) { setProfile(null); return; }
    loadProfile();
  }, [session]);

  useEffect(() => {
    if (!isConfigured) return;
    loadPublicData();
  }, [profile]);

  useEffect(() => {
    if (!session?.user?.id || !profile) return;
    const channel=supabase.channel("ride-updates-"+session.user.id)
      .on("postgres_changes",{event:"*",schema:"public",table:"rides"},()=>{
        if(profile.role==="customer"||profile.role==="admin") loadMyRides();
        if(profile.role==="courier") loadCourierRides();
      }).subscribe();
    return ()=>{supabase.removeChannel(channel)};
  },[session?.user?.id,profile?.role]);

  async function loadProfile() {
    const {data,error} = await supabase.from("profiles").select("*").eq("id",session.user.id).maybeSingle();
    if (error) say(error.message);
    setProfile(data);
  }

  async function loadPublicData() {
    let storesQuery = supabase.from("stores").select("*").order("created_at",{ascending:false});
    if (session?.user?.id) {
      // Customers see approved stores; an owner can also see their own pending/rejected store.
      storesQuery = storesQuery.or(`status.eq.approved,owner_id.eq.${session.user.id}`);
    } else {
      storesQuery = storesQuery.eq("status","approved");
    }
    const [{data:s,error:se},{data:p,error:pe}] = await Promise.all([
      storesQuery,
      supabase.from("products").select("*, stores!inner(name,status)").eq("is_active",true).eq("stores.status","approved").order("created_at",{ascending:false})
    ]);
    if (se || pe) say((se || pe).message);
    setStores(s || []); setProducts(p || []);
    if (profile?.role === "admin") { loadAdmin(); loadCourierApps(); loadCouriers(); loadRidePricing(); }
    if (profile?.role === "customer" || profile?.role === "admin") loadMyRides();
    if (profile?.role === "owner") {
      loadOwnerOrders();
      const ownedIds = (s || []).filter(x => x.owner_id === session?.user?.id).map(x => x.id);
      if (ownedIds.length) {
        const {data: ownProducts, error: ownError} = await supabase.from("products").select("*").in("store_id", ownedIds);
        if (ownError) say(ownError.message);
        else setProducts(prev => [...prev.filter(p => !ownedIds.includes(p.store_id)), ...(ownProducts || [])]);
      }
    }
    if (profile?.role === "customer") loadCustomerOrders();
    if (profile?.role === "courier") { loadCourierOrders(); loadCourierRides(); }
    if (profile?.role === "admin") loadAllOrders();
  }

  async function loadAdmin() {
    const {data,error} = await supabase.from("stores").select("*").order("created_at",{ascending:false});
    if (error) say(error.message);
    setAdminStores(data || []);
  }
  async function loadCourierApps() {
    const {data,error} = await supabase.from("courier_applications").select("*").order("created_at",{ascending:false});
    if (error) say(error.message); else setCourierApps(data || []);
  }
  async function loadCouriers() {
    const {data,error} = await supabase.from("profiles").select("id,full_name,phone").eq("role","courier");
    if (error) say(error.message); else setCouriers(data || []);
  }
  async function loadCourierOrders() {
    const {data,error} = await supabase.from("orders").select("*, order_items(*)").eq("courier_id",session.user.id).order("created_at",{ascending:false});
    if (error) say(error.message); else setOrders(data || []);
  }
  async function applyCourier(e) {
    e.preventDefault();
    if (!session) { setTab("account"); say("سجّل الدخول أولًا"); return; }
    const {error}=await supabase.from("courier_applications").insert({user_id:session.user.id,phone:courierForm.phone,vehicle:courierForm.vehicle,status:"pending"});
    if (error) say(error.message); else say("تم إرسال طلب الانضمام كمندوب للمراجعة");
  }
  async function reviewCourier(id,status) {
    const {error}=await supabase.rpc("review_courier_application",{p_application_id:id,p_status:status});
    if (error) say(error.message); else { say(status==="approved"?"تم اعتماد المندوب":"تم رفض الطلب"); loadCourierApps(); loadCouriers(); }
  }
  async function assignCourier(orderId,courierId) {
    const {error}=await supabase.from("orders").update({courier_id:courierId || null}).eq("id",orderId);
    if (error) say(error.message); else { say("تم تحديث المندوب المسؤول عن الطلب"); loadAllOrders(); }
  }
  async function loadOwnerOrders() {
    const {data,error} = await supabase.from("orders").select("*, order_items(*)").order("created_at",{ascending:false});
    if (error) say(error.message);
    setOrders(data || []);
  }
  async function loadRidePricing() {
    const {data,error}=await supabase.from("ride_pricing").select("*").eq("id",true).maybeSingle();
    if (error) { say("شغّل ملف إعداد خدمة المواصلات في Supabase أولًا"); return; }
    if(data) setRidePricing({tuk_tuk_per_km:String(data.tuk_tuk_per_km),motorcycle_per_km:String(data.motorcycle_per_km),tuk_tuk_minimum:String(data.tuk_tuk_minimum),motorcycle_minimum:String(data.motorcycle_minimum)});
  }
  async function loadMyRides(){
    const {data,error}=await supabase.from("rides").select("*").order("created_at",{ascending:false});
    if(!error)setMyRides(data||[]); else say(error.message);
  }
  async function loadCourierRides(){
    const {data,error}=await supabase.from("rides").select("*").order("created_at",{ascending:false});
    if(!error)setCourierRides(data||[]); else say(error.message);
  }
  async function acceptRide(rideId){
    const {data,error}=await supabase.rpc("accept_ride_request",{p_ride_id:rideId});
    if(error){say(error.message);return;}
    say("تم قبول المشوار وربط العميل بك"); loadCourierRides();
  }
  async function updateRideStatus(rideId,status){
    const {error}=await supabase.from("rides").update({status}).eq("id",rideId).eq("courier_id",session.user.id);
    if(error)say(error.message);else{say("تم تحديث حالة المشوار");loadCourierRides();}
  }
  function pickRidePoint(mode,latlng){
    const lat=latlng.lat,lng=latlng.lng;
    if(mode==="pickup")setRideForm(v=>({...v,pickup_lat:lat,pickup_lng:lng,pickup_address:`نقطة على الخريطة (${lat.toFixed(5)}, ${lng.toFixed(5)})`}));
    else setRideForm(v=>({...v,destination_lat:lat,destination_lng:lng,destination_address:`نقطة على الخريطة (${lat.toFixed(5)}, ${lng.toFixed(5)})`}));
    setRideQuote(null);
  }
  function locatePickup(){
    if(!navigator.geolocation){say("المتصفح لا يدعم تحديد الموقع");return;}
    setBusy(true);navigator.geolocation.getCurrentPosition(pos=>{setRideForm(v=>({...v,pickup_lat:pos.coords.latitude,pickup_lng:pos.coords.longitude,pickup_address:"موقعي الحالي"}));setBusy(false);say("تم تحديد نقطة الركوب")},e=>{setBusy(false);say("تعذر تحديد موقعك: "+e.message)},{enableHighAccuracy:true,timeout:15000});
  }
  async function quoteRide(e){
    e.preventDefault();if(!session){setTab("account");say("سجّل الدخول أولًا لطلب مواصلة");return;}
    if(rideForm.pickup_lat==null||rideForm.pickup_lng==null){say("حدد نقطة الركوب على الخريطة");return;}
    if(rideForm.destination_lat==null||rideForm.destination_lng==null){say("حدد مكان النزول على الخريطة");return;}
    setBusy(true);setRideQuote(null);
    try{
      const {data,error}=await supabase.functions.invoke("route-fare",{body:{...rideForm}});
      if(error)throw error; if(data?.error)throw new Error(data.error);
      setRideQuote(data);loadMyRides();say("تم حساب أجرة الطريق وإنشاء طلبك، وسيظهر للمندوبين المتاحين");
    }catch(err){say(err.message||"تعذر حساب الأجرة");}finally{setBusy(false);}
  }
  async function saveRidePricing(e){
    e.preventDefault();const vals=Object.fromEntries(Object.entries(ridePricing).map(([k,v])=>[k,Number(v)]));
    if(Object.values(vals).some(v=>!Number.isFinite(v)||v<=0)){say("أدخل أسعارًا وحدودًا دنيا أكبر من صفر");return;}
    const {error}=await supabase.from("ride_pricing").update({...vals,updated_at:new Date().toISOString()}).eq("id",true);
    if(error)say(error.message);else say("تم حفظ أسعار المواصلات");
  }

  async function loadAllOrders() {
    const {data,error} = await supabase.from("orders").select("*, order_items(*)").order("created_at",{ascending:false});
    if (!error) setOrders(data || []);
  }
  async function loadCustomerOrders() {
    const {data,error} = await supabase.from("orders").select("*, order_items(*)").order("created_at",{ascending:false});
    if (error) say(error.message);
    else setOrders(data || []);
  }

  async function submitAuth(e) {
    e.preventDefault(); setBusy(true);
    try {
      if (authMode === "signup") {
        const {data,error} = await supabase.auth.signUp({email:auth.email,password:auth.password,options:{data:{full_name:auth.name,phone:auth.phone}}});
        if (error) throw error;
        say(data.session ? "تم إنشاء الحساب بنجاح" : "تم إنشاء الحساب. راجع بريدك لتأكيده إذا طُلب ذلك.");
        if (data.session) setTab(selectedRole === "owner" ? "register" : selectedRole === "courier" ? "courier" : "home");
      } else {
        const {data,error} = await supabase.auth.signInWithPassword({email:auth.email,password:auth.password});
        if (error) throw error;
        const uid = data.user?.id;
        const [{data:pr},{data:app}] = await Promise.all([
          supabase.from("profiles").select("role").eq("id",uid).maybeSingle(),
          selectedRole === "courier" ? supabase.from("courier_applications").select("status").eq("user_id",uid).order("created_at",{ascending:false}).limit(1).maybeSingle() : Promise.resolve({data:null})
        ]);
        const actual = pr?.role;
        const allowed = actual === "admin" || (selectedRole === "customer" && actual === "customer") || (selectedRole === "owner" && (actual === "owner" || actual === "customer")) || (selectedRole === "courier" && (actual === "courier" || actual === "customer" || !!app));
        if (!allowed) {
          await supabase.auth.signOut();
          throw new Error("نوع الحساب لا يطابق الاختيار. اختار نوع حسابك الصحيح أو أنشئ حسابًا جديدًا.");
        }
        say("تم تسجيل الدخول");
        setTab(selectedRole === "owner" ? (actual === "owner" ? "dashboard" : "register") : selectedRole === "courier" ? "courier" : "home");
      }
    } catch(e) { say(e.message); } finally { setBusy(false); }
  }

  async function signOut() { await supabase.auth.signOut(); setTab("home"); setCart([]); say("تم تسجيل الخروج"); }

  async function registerStore(e) {
    e.preventDefault(); if (!session) { setTab("account"); say("سجّل الدخول أولًا"); return; }
    setBusy(true);
    const {error} = await supabase.from("stores").insert({...storeForm,owner_id:session.user.id,status:"pending"});
    setBusy(false);
    if (error) say(error.message);
    else { say("تم إرسال المحل للمراجعة. سيظهر بعد موافقة الإدارة."); setStoreForm({name:"",category:"سوبر ماركت",phone:"",address:"",description:"",logo_url:""}); loadProfile(); }
  }

  async function addProduct(e) {
    e.preventDefault();
    if (!selectedStore) return;
    const basePrice = Number(productForm.price);
    if (!Number.isFinite(basePrice) || basePrice <= 0) { say("أدخل سعرًا صحيحًا للمنتج"); return; }
    // سعر البيع يشمل عمولة المنصة الثابتة 10%، والسعر الأصلي محفوظ للمراجعة المالية.
    const sellingPrice = Math.round((basePrice * 1.10 + Number.EPSILON) * 100) / 100;
    const {error} = await supabase.from("products").insert({
      ...productForm,
      store_id:selectedStore.id,
      original_price:basePrice,
      price:sellingPrice,
      is_active:true
    });
    if (error) say(error.message);
    else { say(`تمت إضافة المنتج. نسبتك 10% (${money(sellingPrice-basePrice)})`); setProductForm({name:"",price:"",unit:"قطعة",description:"",image_url:""}); loadOwnerProducts(); }
  }
  async function loadOwnerProducts() {
    const {data,error} = await supabase.from("products").select("*").eq("store_id",selectedStore.id).order("created_at",{ascending:false});
    if (error) say(error.message); setProducts(prev => [...prev.filter(p=>p.store_id!==selectedStore.id),...(data||[])]);
  }
  async function toggleProduct(p) {
    const {error} = await supabase.from("products").update({is_active:!p.is_active}).eq("id",p.id);
    if (error) say(error.message); else loadOwnerProducts();
  }
  async function reviewStore(id,status) {
    const {error} = await supabase.from("stores").update({status}).eq("id",id);
    if (error) say(error.message); else { say(status==="approved"?"تمت الموافقة على المحل":"تم رفض المحل"); loadAdmin(); loadPublicData(); }
  }
  async function changeOrderStatus(id,status) {
    const {error} = await supabase.from("orders").update({status}).eq("id",id);
    if (error) say(error.message); else { say("تم تحديث حالة الطلب"); profile?.role==="admin"?loadAllOrders():loadOwnerOrders(); }
  }

  const myStores = useMemo(()=>stores.filter(s=>s.owner_id===session?.user?.id),[stores,session]);
  const visibleStores = stores.filter(s=>(category==="الكل"||s.category===category) && (s.name+" "+s.description).toLowerCase().includes(search.toLowerCase()));
  const visibleProducts = products.filter(p=>p.store_id===selectedStore?.id || (!selectedStore && (p.name+" "+(p.description||"")).toLowerCase().includes(search.toLowerCase())));
  const cartTotal = cart.reduce((a,x)=>a+x.price*x.quantity,0);

  function addToCart(p) {
    // The checkout RPC accepts products from one store per order.
    if (cart.length && cart[0].store_id !== p.store_id) {
      say("كل طلب لازم يكون من محل واحد. أكمل الطلب الحالي أو أفرغ السلة أولًا.");
      return;
    }
    setCart(prev => {
      const old=prev.find(x=>x.id===p.id);
      return old ? prev.map(x=>x.id===p.id?{...x,quantity:x.quantity+1}:x) : [...prev,{...p,quantity:1}];
    });
    say("اتضاف للسلة");
  }
  function updateQty(id,delta) {
    setCart(prev=>prev.map(x=>x.id===id?{...x,quantity:x.quantity+delta}:x).filter(x=>x.quantity>0));
  }
  function getCheckoutLocation() {
    if (!navigator.geolocation) { say("المتصفح لا يدعم تحديد الموقع"); return; }
    setBusy(true);
    navigator.geolocation.getCurrentPosition(pos=>{
      setCheckout(prev=>({...prev,lat:pos.coords.latitude,lng:pos.coords.longitude}));
      setBusy(false); say("تم تحديد موقع التوصيل");
    },err=>{setBusy(false);say("تعذر تحديد الموقع: "+err.message);},{enableHighAccuracy:true,timeout:15000});
  }
  async function placeOrder(e) {
    e.preventDefault();
    if (!session) { setTab("account"); say("سجّل الدخول لإتمام الطلب"); return; }
    if (!cart.length) return;
    setBusy(true);
    const {data,error} = await supabase.rpc("place_order_with_location",{p_store_id:cart[0].store_id,p_items:cart.map(x=>({product_id:x.id,quantity:x.quantity})),p_phone:checkout.phone,p_address:checkout.address,p_notes:checkout.notes,p_lat:checkout.lat,p_lng:checkout.lng,p_payment_method:checkout.payment_method});
    setBusy(false);
    if (error) say(error.message);
    else { setCart([]); setTab("myorders"); say("تم إرسال طلبك بنجاح"); }
  }

  if (!isConfigured) return <SetupScreen />;
  return <div className="app" dir="rtl">
    <header className="topbar">
      <div className="brand" onClick={()=>{setTab("home");setSelectedStore(null)}}><span className="brand-icon"><img src="/logo-delivery.png" alt=""/></span><div><b>دليفري بني مزار</b><small>كل احتياجاتك في مكان واحد</small></div></div>
      <div className="top-actions">
        {session ? <><span className="user-label">{profile?.full_name || session.user.email}</span><button className="icon-btn" onClick={signOut} title="خروج"><LogOut size={18}/></button></> : <button className="primary small" onClick={()=>setTab("account")}><LogIn size={16}/> دخول</button>}
        <button className="cart-btn" onClick={()=>setTab("cart")}><ShoppingBag size={18}/> السلة <b>{cart.reduce((a,x)=>a+x.quantity,0)}</b></button>
      </div>
    </header>

    <nav className="nav">
      <button className={tab==="home"?"active":""} onClick={()=>{setTab("home");setSelectedStore(null)}}>الرئيسية</button>
      <button className={tab==="register"?"active":""} onClick={()=>setTab("register")}>سجّل محلك</button>
      <button className={tab==="rides"?"active":""} onClick={()=>setTab("rides")}>اطلب مواصلة</button>
      {session && <button className={tab==="dashboard"?"active":""} onClick={()=>setTab("dashboard")}>لوحة المحل</button>}
      {session && <button className={tab==="myorders"?"active":""} onClick={()=>setTab("myorders")}>طلباتي</button>}
      {session && <button className={tab==="courier"?"active":""} onClick={()=>setTab("courier")}>{profile?.role==="courier"?"طلبات المندوب":"العمل مندوب"}</button>}
      {profile?.role==="admin" && <button className={tab==="admin"?"active":""} onClick={()=>setTab("admin")}>الإدارة</button>}
      {!session && <button className={tab==="account"?"active":""} onClick={()=>setTab("account")}>حسابي</button>}
    </nav>

    {notice && <div className="toast">{notice}</div>}

    <main>
      {tab==="home" && <section>
        <div className="hero"><div><span className="eyebrow">خدمة محلية لأهالي بني مزار</span><h1>طلبك من محلك المفضل<br/><em>لحد باب البيت</em></h1><p>تسوّق من السوبر ماركت والمطاعم والعطارة والخضار في مكان واحد.</p><button className="hero-btn" onClick={()=>document.getElementById("stores")?.scrollIntoView({behavior:"smooth"})}>اكتشف المحلات <span>←</span></button></div><div className="hero-art"><div className="art-circle">🛵</div><div className="float-card">🚚 توصيل سهل وسريع</div><div className="float-card second">🛍️ محلات منطقتك</div></div></div>
        <div className="section-head" id="stores"><div><span className="eyebrow">اختار اللي محتاجه</span><h2>المحلات المتاحة</h2></div><span className="muted">{visibleStores.length} محل</span></div>
        <div className="filters"><div className="search"><Search size={18}/><input placeholder="ابحث عن محل..." value={search} onChange={e=>setSearch(e.target.value)}/></div><div className="chips">{categories.map(c=><button key={c} className={category===c?"chip selected":"chip"} onClick={()=>setCategory(c)}>{c}</button>)}</div></div>
        {selectedStore ? <StoreView store={selectedStore} products={visibleProducts.filter(p=>p.store_id===selectedStore.id)} addToCart={addToCart} back={()=>setSelectedStore(null)}/> :
          visibleStores.length ? <div className="store-grid">{visibleStores.map(s=><article className="store-card" key={s.id} onClick={()=>setSelectedStore(s)}><div className="store-cover">{s.logo_url?<img src={s.logo_url} alt={s.name}/>:s.category==="مطاعم"?"🍽️":s.category==="عطارة"?"🌶️":s.category==="خضار وفاكهة"?"🥬":"🛒"}</div><div className="store-info"><span className="tag">{s.category}</span><h3>{s.name}</h3><p><MapPin size={14}/> {s.address}</p><small>{s.description||"اطلب منتجات المحل الآن"}</small><b className="open-link">عرض المنتجات ←</b></div></article>)}</div> :
          <Empty icon="🏪" title="لسه مفيش محلات معتمدة" text="كن أول صاحب محل يسجل نشاطه على دليفري بني مزار." action={()=>setTab("register")} actionText="سجّل محلك"/>}
      </section>}

      {tab==="account" && <section className="narrow"><PanelTitle title="اختار نوع حسابك" sub="حدد هتدخل بصفتك إيه على دليفري بني مزار"/>
        <div className="role-picker">
          <button type="button" className={selectedRole==="customer"?"role-card selected":"role-card"} onClick={()=>setSelectedRole("customer")}><span>🛍️</span><b>مشتري</b><small>تصفح المحلات واطلب احتياجاتك</small></button>
          <button type="button" className={selectedRole==="owner"?"role-card selected":"role-card"} onClick={()=>setSelectedRole("owner")}><span>🏪</span><b>صاحب محل</b><small>سجّل محلك وأدر منتجاتك وطلباتك</small></button>
          <button type="button" className={selectedRole==="courier"?"role-card selected":"role-card"} onClick={()=>setSelectedRole("courier")}><span>🛵</span><b>مندوب</b><small>قدّم طلب انضمام وتابع التوصيل</small></button>
        </div>
        <div className="auth-heading"><h3>{authMode==="login"?"تسجيل الدخول":"إنشاء حساب جديد"} — {selectedRole==="customer"?"مشتري":selectedRole==="owner"?"صاحب محل":"مندوب"}</h3></div>
        <form className="form-card" onSubmit={submitAuth}>
        {authMode==="signup" && <><Field label="الاسم بالكامل"><input required value={auth.name} onChange={e=>setAuth({...auth,name:e.target.value})}/></Field><Field label="رقم الهاتف"><input required value={auth.phone} onChange={e=>setAuth({...auth,phone:e.target.value})}/></Field></>}
        <Field label="البريد الإلكتروني"><input type="email" required value={auth.email} onChange={e=>setAuth({...auth,email:e.target.value})}/></Field>
        <Field label="كلمة المرور"><input type="password" minLength="6" required value={auth.password} onChange={e=>setAuth({...auth,password:e.target.value})}/></Field>
        <button className="primary full" disabled={busy}>{busy?"جارٍ التنفيذ...":authMode==="login"?"دخول":"إنشاء الحساب"}</button>
        <p className="switch-auth">{authMode==="login"?"ليس لديك حساب؟":"لديك حساب بالفعل؟"} <button type="button" onClick={()=>setAuthMode(authMode==="login"?"signup":"login")}>{authMode==="login"?"أنشئ حسابًا":"سجّل الدخول"}</button></p>
      </form></section>}

      {tab==="register" && <section className="narrow"><PanelTitle title="سجّل محلك على المنصة" sub="بيانات المحل هتُراجع من الإدارة قبل ظهوره للعملاء"/><form className="form-card" onSubmit={registerStore}>
        <Field label="اسم المحل"><input required value={storeForm.name} onChange={e=>setStoreForm({...storeForm,name:e.target.value})}/></Field>
        <Field label="القسم"><select value={storeForm.category} onChange={e=>setStoreForm({...storeForm,category:e.target.value})}>{categories.slice(1).map(x=><option key={x}>{x}</option>)}</select></Field>
        <Field label="رقم هاتف المحل"><input required value={storeForm.phone} onChange={e=>setStoreForm({...storeForm,phone:e.target.value})}/></Field>
        <Field label="العنوان داخل بني مزار"><input required value={storeForm.address} onChange={e=>setStoreForm({...storeForm,address:e.target.value})}/></Field>
        <Field label="وصف مختصر"><textarea value={storeForm.description} onChange={e=>setStoreForm({...storeForm,description:e.target.value})}/></Field>
        <Field label="صورة أو لوجو المحل (اختياري)"><input type="file" accept="image/*" onChange={e=>handleImageUpload(e.target.files?.[0],"stores",setStoreForm,"logo_url")}/></Field>{storeForm.logo_url&&<img className="upload-preview" src={storeForm.logo_url} alt="معاينة لوجو المحل"/>}
        <button className="primary full" disabled={busy}>{busy?"جارٍ الإرسال...":"إرسال للمراجعة"}</button>
        {!session && <p className="hint">لازم تنشئ حساب أو تسجل الدخول قبل تسجيل المحل.</p>}
      </form></section>}

      {tab==="dashboard" && <section><PanelTitle title="لوحة صاحب المحل" sub="إدارة منتجاتك ومتابعة الطلبات"/>{!session ? <Empty title="سجّل الدخول أولًا"/> : <OwnerDashboard stores={stores.filter(s=>s.owner_id===session.user.id)} allProducts={products} selectedStore={selectedStore} setSelectedStore={setSelectedStore} productForm={productForm} setProductForm={setProductForm} addProduct={addProduct} toggleProduct={toggleProduct} orders={orders} changeOrderStatus={changeOrderStatus} reload={loadOwnerOrders} uploadImage={(file,folder,setter,field)=>handleImageUpload(file,folder,setter,field)}/>}</section>}

      {tab==="rides" && <section className="narrow"><PanelTitle title="اطلب مواصلة" sub="حدد الركوب والنزول على الخريطة واعرف الأجرة قبل تأكيد المشوار"/>
        <form className="form-card" onSubmit={quoteRide}><Field label="نوع المواصلات"><select value={rideForm.vehicle_type} onChange={e=>{setRideForm({...rideForm,vehicle_type:e.target.value});setRideQuote(null)}}><option value="tuk_tuk">توك توك</option><option value="motorcycle">موتوسيكل</option></select></Field>
        <div className="ride-mode-buttons"><button type="button" className={ridePickMode==="pickup"?"primary":"secondary"} onClick={()=>setRidePickMode("pickup")}>🚩 اختار مكان الركوب</button><button type="button" className={ridePickMode==="destination"?"primary":"secondary"} onClick={()=>setRidePickMode("destination")}>🏁 اختار مكان النزول</button></div>
        <RideMap pickup={rideForm.pickup_lat!=null?[rideForm.pickup_lat,rideForm.pickup_lng]:null} destination={rideForm.destination_lat!=null?[rideForm.destination_lat,rideForm.destination_lng]:null} mode={ridePickMode} onPick={pickRidePoint}/>
        <button type="button" className="secondary" onClick={locatePickup}><MapPin size={16}/> تحديد الركوب من موقعي الحالي GPS</button>
        <p className="hint">الركوب: {rideForm.pickup_lat==null?"لم يحدد بعد":"تم تحديده ✓"} — النزول: {rideForm.destination_lat==null?"لم يحدد بعد":"تم تحديده ✓"}</p>
        <button className="primary full" disabled={busy}>{busy?"جارٍ حساب الطريق...":"احسب السعر وأرسل طلب المواصلة"}</button>
        </form>{rideQuote&&<div className="form-card ride-quote"><h3>تفاصيل المشوار</h3><p>المسافة الفعلية على الطريق: <b>{rideQuote.distance_km} كم</b></p><p>الأجرة: <b>{money(rideQuote.fare)}</b></p><p className="hint">تم إرسال طلبك للمندوبين المتاحين. سيظهر لك اسم المندوب بعد قبوله.</p></div>}
        <div className="admin-block"><h3>مشاويري</h3>{myRides.length?myRides.map(r=><div className="admin-store" key={r.id}><div><b>{r.vehicle_type==="tuk_tuk"?"توك توك":"موتوسيكل"} — {money(r.fare)}</b><small>{r.pickup_address} ← {r.destination_address} • {r.route_distance_km} كم</small><span className="status">{({new:"بانتظار مندوب",accepted:"قبله المندوب",on_the_way:"المندوب في الطريق",completed:"اكتمل المشوار",cancelled:"ملغي"})[r.status]||r.status}</span>{r.courier_id&&<LiveCourierMap courierId={r.courier_id}/>}</div></div>):<Empty title="لا توجد مشاوير بعد"/>}</div>
      </section>}

      {tab==="cart" && <section className="narrow"><PanelTitle title="سلة المشتريات" sub="راجع طلبك قبل التأكيد"/>{cart.length===0?<Empty icon="🛍️" title="السلة فاضية" text="اختار منتجات من المحلات وارجع هنا." action={()=>setTab("home")} actionText="تصفح المحلات"/>:<><div className="cart-list">{cart.map(x=><div className="cart-row" key={x.id}><div><b>{x.name}</b><small>{money(x.price)} / {x.unit}</small></div><div className="qty"><button onClick={()=>updateQty(x.id,-1)}>−</button><b>{x.quantity}</b><button onClick={()=>updateQty(x.id,1)}>+</button></div><strong>{money(x.price*x.quantity)}</strong></div>)}</div><div className="total-line"><span>الإجمالي</span><b>{money(cartTotal)}</b></div><form className="form-card" onSubmit={placeOrder}><h3>بيانات التوصيل</h3><Field label="رقم الهاتف"><input required value={checkout.phone} onChange={e=>setCheckout({...checkout,phone:e.target.value})}/></Field><Field label="عنوان التوصيل بالتفصيل"><textarea required value={checkout.address} onChange={e=>setCheckout({...checkout,address:e.target.value})}/></Field><button type="button" className="secondary" onClick={getCheckoutLocation}> <MapPin size={16}/> تحديد موقعي على الخريطة</button>{checkout.lat&&checkout.lng&&<p className="hint">تم تحديد موقع التوصيل بنجاح ✓</p>}<Field label="طريقة الدفع"><select value={checkout.payment_method} onChange={e=>setCheckout({...checkout,payment_method:e.target.value})}><option value="cash">الدفع نقدًا عند الاستلام</option><option value="vodafone_cash">فودافون كاش (تحويل يدوي)</option><option value="etisalat_cash">اتصالات كاش (تحويل يدوي)</option><option value="instapay">إنستاباي (تحويل يدوي)</option></select></Field><p className="hint">الدفع بالمحافظ أو إنستاباي تحويل يدوي؛ تأكد من بيانات الدفع مع المحل قبل التحويل. الدفع الإلكتروني الآلي غير مربوط حاليًا.</p><Field label="ملاحظات (اختياري)"><textarea value={checkout.notes} onChange={e=>setCheckout({...checkout,notes:e.target.value})}/></Field><button className="primary full" disabled={busy}>{busy?"جارٍ إرسال الطلب...":"تأكيد الطلب"}</button><p className="hint">الطلب الواحد حاليًا من محل واحد فقط. رسوم التوصيل تُحدد بالتنسيق مع المحل.</p></form></>}</section>}

      {tab==="myorders" && <section><PanelTitle title="طلباتي" sub="تابع حالة الطلبات التي أرسلتها"/><OrdersList orders={orders.filter(o=>o.customer_id===session?.user?.id)} changeOrderStatus={changeOrderStatus} owner={false} tracking/></section>}
      {tab==="courier" && <section><PanelTitle title={profile?.role==="courier"?"طلبات التوصيل":"انضم كمندوب"} sub={profile?.role==="courier"?"استقبل الطلبات المعيّنة لك وشارك موقعك أثناء التوصيل":"قدّم طلب انضمام، وستراجع الإدارة بياناتك قبل تفعيل الحساب"}/>
        {profile?.role==="courier" ? <><CourierLocationPanel orders={orders.filter(o=>o.courier_id===session?.user?.id)} rides={courierRides.filter(r=>r.courier_id===session?.user?.id)} /><OrdersList orders={orders.filter(o=>o.courier_id===session?.user?.id)} changeOrderStatus={changeOrderStatus} owner={true}/>
        <div className="admin-block"><h3>طلبات المواصلة المتاحة والمُسندة</h3>{courierRides.length?courierRides.map(r=><article className="order-card ride-order" key={r.id}><b>{r.vehicle_type==="tuk_tuk"?"توك توك":"موتوسيكل"} — {money(r.fare)}</b><p>🚩 {r.pickup_address}</p><p>🏁 {r.destination_address}</p><p>المسافة: {r.route_distance_km} كم</p><span className="status">{({new:"طلب جديد",accepted:"تم القبول",on_the_way:"في الطريق",completed:"مكتمل",cancelled:"ملغي"})[r.status]||r.status}</span>{r.status==="new"&&!r.courier_id&&<button className="primary full" onClick={()=>acceptRide(r.id)}>قبول المشوار</button>}{r.courier_id===session?.user?.id&&r.status==="accepted"&&<button className="primary full" onClick={()=>updateRideStatus(r.id,"on_the_way")}>بدء المشوار</button>}{r.courier_id===session?.user?.id&&r.status==="on_the_way"&&<button className="primary full" onClick={()=>updateRideStatus(r.id,"completed")}>إنهاء المشوار</button>}</article>):<Empty title="لا توجد طلبات مواصلة متاحة"/>}</div></> :
        profile?.role==="customer" ? <form className="form-card narrow" onSubmit={applyCourier}><Field label="رقم الهاتف"><input required value={courierForm.phone} onChange={e=>setCourierForm({...courierForm,phone:e.target.value})}/></Field><Field label="وسيلة التوصيل"><select value={courierForm.vehicle} onChange={e=>setCourierForm({...courierForm,vehicle:e.target.value})}><option>دراجة</option><option>سيارة</option><option>مشاة</option></select></Field><button className="primary full">إرسال طلب الانضمام</button></form> : <div className="hint-box">هذا الحساب مخصص لدور آخر. استخدم حساب عميل للتقديم كمندوب.</div>}
      </section>}

      {tab==="admin" && <section><PanelTitle title="لوحة إدارة المنصة" sub="مراجعة المحلات ومتابعة الطلبات"/><div className="admin-block"><h3>طلبات تسجيل المحلات</h3>{adminStores.length?adminStores.map(s=><div className="admin-store" key={s.id}><div><b>{s.name}</b><small>{s.category} • {s.address} • {s.phone}</small><span className={`status ${s.status}`}>{s.status==="pending"?"قيد المراجعة":s.status==="approved"?"معتمد":"مرفوض"}</span></div>{s.status==="pending"&&<div className="actions"><button className="approve" onClick={()=>reviewStore(s.id,"approved")}><Check size={16}/> موافقة</button><button className="reject" onClick={()=>reviewStore(s.id,"rejected")}><X size={16}/> رفض</button></div>}</div>):<Empty title="لا توجد محلات مسجلة"/>}</div><div className="admin-block"><h3>طلبات انضمام المندوبين</h3>{courierApps.length?courierApps.map(a=><div className="admin-store" key={a.id}><div><b>{a.user_id}</b><small>{a.phone} • {a.vehicle}</small><span className={`status ${a.status}`}>{a.status==="pending"?"قيد المراجعة":a.status==="approved"?"معتمد":"مرفوض"}</span></div>{a.status==="pending"&&<div className="actions"><button className="approve" onClick={()=>reviewCourier(a.id,"approved")}><Check size={16}/> اعتماد</button><button className="reject" onClick={()=>reviewCourier(a.id,"rejected")}><X size={16}/> رفض</button></div>}</div>):<Empty title="لا توجد طلبات مندوبين"/>}</div><div className="admin-block"><h3>تسعير خدمة المواصلات</h3><form className="form-card" onSubmit={saveRidePricing}><p className="hint">الإدارة وحدها تحدد سعر الكيلومتر والحد الأدنى، والسائق لا يستطيع تعديلهما.</p><Field label="سعر الكيلومتر — توك توك (جنيه)"><input type="number" min="0.01" step="0.01" required value={ridePricing.tuk_tuk_per_km} onChange={e=>setRidePricing({...ridePricing,tuk_tuk_per_km:e.target.value})}/></Field><Field label="الحد الأدنى — توك توك (جنيه)"><input type="number" min="0.01" step="0.01" required value={ridePricing.tuk_tuk_minimum} onChange={e=>setRidePricing({...ridePricing,tuk_tuk_minimum:e.target.value})}/></Field><Field label="سعر الكيلومتر — موتوسيكل (جنيه)"><input type="number" min="0.01" step="0.01" required value={ridePricing.motorcycle_per_km} onChange={e=>setRidePricing({...ridePricing,motorcycle_per_km:e.target.value})}/></Field><Field label="الحد الأدنى — موتوسيكل (جنيه)"><input type="number" min="0.01" step="0.01" required value={ridePricing.motorcycle_minimum} onChange={e=>setRidePricing({...ridePricing,motorcycle_minimum:e.target.value})}/></Field><button className="primary">حفظ أسعار المواصلات</button></form></div><div className="admin-block"><h3>كل الطلبات</h3><OrdersList orders={orders} changeOrderStatus={changeOrderStatus} owner={true} courierOptions={couriers} assignCourier={assignCourier}/></div></section>}

      <footer><b>دليفري بني مزار</b><span>من محلات بلدك لحد باب بيتك</span><small>© {new Date().getFullYear()} جميع الحقوق محفوظة</small></footer>
    </main>
  </div>;
}

function LiveCourierMap({courierId}){
  const [pos,setPos]=useState(null);
  const [courier,setCourier]=useState(null);
  useEffect(()=>{
    let alive=true;
    const load=async()=>{
      const [{data:location},{data:person}]=await Promise.all([
        supabase.from("courier_locations").select("latitude,longitude,updated_at").eq("courier_id",courierId).maybeSingle(),
        supabase.from("profiles").select("full_name,phone").eq("id",courierId).maybeSingle()
      ]);
      if(alive&&location)setPos(location); if(alive&&person)setCourier(person);
    };
    load();
    const channel=supabase.channel("courier-live-"+courierId).on("postgres_changes",{event:"*",schema:"public",table:"courier_locations",filter:"courier_id=eq."+courierId},payload=>{if(alive&&payload.new)setPos(payload.new)}).subscribe();
    return ()=>{alive=false;supabase.removeChannel(channel)};
  },[courierId]);
  if(!pos)return <div className="hint-box">موقع المندوب سيظهر هنا عندما يبدأ مشاركة GPS أثناء التوصيل.</div>;
  const mapUrl=`https://www.google.com/maps?q=${pos.latitude},${pos.longitude}`;
  return <div className="gps-card"><b><MapPin size={16}/> المندوب المرتبط بالمشوار</b>{courier?.full_name&&<p>الاسم: {courier.full_name}</p>}{courier?.phone&&<p>الهاتف: <a href={`tel:${courier.phone}`}>{courier.phone}</a></p>}<small>آخر تحديث للموقع: {new Date(pos.updated_at).toLocaleTimeString("ar-EG")}</small><a href={mapUrl} target="_blank" rel="noreferrer">افتح موقع المندوب على الخريطة ←</a></div>;
}
function CourierLocationPanel({orders,rides=[]}){
  const [sharing,setSharing]=useState(false),[message,setMessage]=useState("فعّل مشاركة الموقع بعد بدء التوصيل");
  const watchRef=React.useRef(null);
  const active=orders.some(o=>o.status==="on_the_way")||rides.some(r=>r.status==="on_the_way");
  const stop=async()=>{if(watchRef.current!==null)navigator.geolocation.clearWatch(watchRef.current);watchRef.current=null;setSharing(false);const u=await supabase.auth.getUser();if(u.data.user)await supabase.from("courier_locations").delete().eq("courier_id",u.data.user.id);setMessage("تم إيقاف مشاركة الموقع");};
  const start=()=>{
    if(!navigator.geolocation){setMessage("المتصفح لا يدعم تحديد الموقع");return}
    if(!active){setMessage("لازم يكون عندك طلب شراء أو مشوار مواصلة في الطريق أولًا");return}
    setMessage("في انتظار إذن الموقع...");
    watchRef.current=navigator.geolocation.watchPosition(async p=>{
      const {error}=await supabase.from("courier_locations").upsert({courier_id:(await supabase.auth.getUser()).data.user.id,latitude:p.coords.latitude,longitude:p.coords.longitude,updated_at:new Date().toISOString()});
      setMessage(error?error.message:"موقعك بيتحدث للعميل والإدارة");
      setSharing(!error);
    },err=>setMessage(err.message),{enableHighAccuracy:true,maximumAge:5000,timeout:15000});
  };
  useEffect(()=>{if(!active&&watchRef.current!==null){navigator.geolocation.clearWatch(watchRef.current);watchRef.current=null;setSharing(false);setMessage("لا يوجد طلب في الطريق؛ مشاركة الموقع متوقفة");}},[active]);
  useEffect(()=>()=>{if(watchRef.current!==null)navigator.geolocation.clearWatch(watchRef.current)},[]);
  return <div className="gps-card"><b><MapPin size={18}/> مشاركة موقع GPS</b><p>{message}</p><button className={sharing?"reject":"primary"} onClick={sharing?stop:start}>{sharing?"إيقاف مشاركة الموقع":"بدء مشاركة الموقع"}</button><small>الموقع لا يُشارك إلا بعد موافقتك وأثناء وجود طلب في الطريق.</small></div>;
}
function SetupScreen(){return <div className="setup" dir="rtl"><div className="setup-card"><div className="brand-icon big"><img src="/logo-delivery.png" alt=""/></div><h1>دليفري بني مزار</h1><p>المشروع جاهز للربط بقاعدة البيانات. أكمل إعداد Supabase حسب ملف README.</p><ol><li>أنشئ مشروعًا مجانيًا على Supabase.</li><li>نفّذ ملف <code>supabase/schema.sql</code> في SQL Editor.</li><li>انسخ عنوان المشروع و anon key إلى ملف <code>.env</code>.</li><li>شغّل <code>npm install</code> ثم <code>npm run dev</code>.</li></ol><div className="warning">لم يتم وضع أي مفاتيح اتصال أو كلمات مرور داخل الملفات.</div></div></div>}
function Field({label,children}){return <label className="field"><span>{label}</span>{children}</label>}
function PanelTitle({title,sub}){return <div className="panel-title"><span className="eyebrow">دليفري بني مزار</span><h2>{title}</h2><p>{sub}</p></div>}
function Empty({icon="📦",title,text,action,actionText}){return <div className="empty"><span>{icon}</span><h3>{title}</h3>{text&&<p>{text}</p>}{action&&<button className="primary" onClick={action}>{actionText}</button>}</div>}
function StoreView({store,products,addToCart,back}){return <div className="store-detail"><button className="back" onClick={back}>← رجوع للمحلات</button><div className="detail-head"><div className="store-cover large">{store.logo_url?<img src={store.logo_url} alt={store.name}/>:"🛒"}</div><div><span className="tag">{store.category}</span><h2>{store.name}</h2><p>📍 {store.address}</p><p>{store.description}</p><small>للتواصل: {store.phone}</small></div></div><h3 className="subheading">منتجات المحل</h3>{products.length?<div className="product-grid">{products.map(p=><ProductCard key={p.id} p={p} add={addToCart}/>)}</div>:<Empty title="لا توجد منتجات مضافة بعد"/>}</div>}
function ProductCard({p,add}){return <article className="product-card"><div className="product-image">{p.image_url?<img src={p.image_url} alt={p.name}/>:<span>🛍️</span>}</div><div className="product-body"><b>{p.name}</b><small>{p.description||p.unit}</small><div><strong>{money(p.price)}</strong><button className="add-btn" onClick={()=>add(p)}><Plus size={17}/></button></div></div></article>}
function OwnerDashboard({stores,allProducts,selectedStore,setSelectedStore,productForm,setProductForm,addProduct,toggleProduct,orders,changeOrderStatus,reload,uploadImage}){
  const mine=stores; const active=selectedStore&&mine.find(s=>s.id===selectedStore.id)?selectedStore:mine[0];
  useEffect(()=>{if(active&&!selectedStore)setSelectedStore(active)},[active]);
  const products=allProducts.filter(p=>p.store_id===active?.id);
  return <div>{!mine.length?<Empty icon="🏪" title="لم تسجل محلًا بعد" text="سجل محلك أولًا وانتظر موافقة الإدارة."/>:<><div className="store-switch"><label>اختار المحل</label><select value={active?.id||""} onChange={e=>setSelectedStore(mine.find(s=>s.id===e.target.value))}>{mine.map(s=><option value={s.id} key={s.id}>{s.name} — {s.status==="approved"?"معتمد":s.status==="pending"?"قيد المراجعة":"مرفوض"}</option>)}</select></div>{active?.status!=="approved"&&<div className="hint-box">حالة المحل: {active?.status==="pending"?"قيد المراجعة من الإدارة":"مرفوض — تواصل مع الإدارة"}. لن يظهر للعملاء قبل الموافقة.</div>}<div className="owner-columns"><form className="form-card" onSubmit={addProduct}><h3><Plus size={18}/> إضافة منتج</h3><Field label="اسم المنتج"><input required value={productForm.name} onChange={e=>setProductForm({...productForm,name:e.target.value})}/></Field><Field label="سعر المنتج الأصلي بالمحل (قبل إضافة نسبتك 10%)"><input type="number" min="0.01" step="0.01" required value={productForm.price} onChange={e=>setProductForm({...productForm,price:e.target.value})}/></Field><Field label="الوحدة"><input required value={productForm.unit} onChange={e=>setProductForm({...productForm,unit:e.target.value})}/></Field><Field label="رفع صورة المنتج من الموبايل (اختياري)"><input type="file" accept="image/*" onChange={e=>uploadImage(e.target.files?.[0],"products",setProductForm,"image_url")}/></Field>{productForm.image_url&&<img className="upload-preview" src={productForm.image_url} alt="معاينة صورة المنتج"/>}<Field label="وصف المنتج"><textarea value={productForm.description} onChange={e=>setProductForm({...productForm,description:e.target.value})}/></Field><button className="primary full">حفظ المنتج</button></form><div className="form-card"><h3><Package size={18}/> منتجات المحل ({products.length})</h3>{products.map(p=><div className="manage-product" key={p.id}><div><b>{p.name}</b><small>الأصلي: {money(p.original_price ?? p.price)} • سعر العميل: {money(p.price)} / {p.unit}</small></div><button className={p.is_active?"toggle on":"toggle"} onClick={()=>toggleProduct(p)}>{p.is_active?"ظاهر":"مخفي"}</button></div>)}</div></div><div className="admin-block"><h3><ClipboardList size={18}/> الطلبات الواردة</h3><OrdersList orders={orders.filter(o=>o.store_id===active?.id)} changeOrderStatus={changeOrderStatus} owner={true}/></div></>}</div>
}
function OrdersList({orders,changeOrderStatus,owner,tracking=false,courierOptions=[],assignCourier}){return orders.length?<div className="orders">{orders.map(o=><article className="order-card" key={o.id}><div className="order-top"><div><b>طلب #{String(o.id).slice(0,8)}</b><small>{new Date(o.created_at).toLocaleString("ar-EG")}</small></div><span className={`status ${o.status}`}>{statusLabels[o.status]||o.status}</span></div><p>📍 {o.delivery_address} • ☎ {o.phone}</p>{o.payment_method&&<p>💳 طريقة الدفع: {({cash:"نقدًا عند الاستلام",vodafone_cash:"فودافون كاش",etisalat_cash:"اتصالات كاش",instapay:"إنستاباي"})[o.payment_method]||o.payment_method}</p>}{o.delivery_lat&&o.delivery_lng&&<a className="map-link" href={`https://www.google.com/maps?q=${o.delivery_lat},${o.delivery_lng}`} target="_blank" rel="noreferrer">افتح موقع العميل على الخريطة ←</a>}{o.order_items?.map(i=><div className="order-item" key={i.id}><span>{i.product_name} × {i.quantity}</span><b>{money(i.unit_price*i.quantity)}</b></div>)}<div className="total-line"><span>الإجمالي</span><b>{money(o.total)}</b></div>{(tracking||courierOptions.length>0)&&o.courier_id&&<LiveCourierMap courierId={o.courier_id}/ >}{courierOptions.length>0&&<div className="status-change"><label>تعيين مندوب</label><select value={o.courier_id||""} onChange={e=>assignCourier(o.id,e.target.value)}><option value="">بدون مندوب</option>{courierOptions.map(c=><option value={c.id} key={c.id}>{c.full_name||c.phone||c.id.slice(0,8)}</option>)}</select></div>}{owner&&<div className="status-change"><label>تحديث الحالة</label><select value={o.status} onChange={e=>changeOrderStatus(o.id,e.target.value)}>{[o.status,...statusOptions.filter(x=>x!==o.status)].map(x=><option value={x} key={x}>{statusLabels[x]}</option>)}</select></div>}</article>)}</div>:<Empty title="لا توجد طلبات حتى الآن"/>}
