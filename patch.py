from pathlib import Path
p=Path('/mnt/data/work/src/App.jsx')
s=p.read_text()
s=s.replace('const [storeForm,setStoreForm] = useState({name:"",category:"سوبر ماركت",phone:"",address:"",description:""});','const [storeForm,setStoreForm] = useState({name:"",category:"سوبر ماركت",phone:"",address:"",description:"",logo_url:""});')
s=s.replace('const [checkout,setCheckout] = useState({phone:"",address:"",notes:""});','const [checkout,setCheckout] = useState({phone:"",address:"",notes:"",payment_method:"cash"});')
# helper after say
s=s.replace('const say = msg => { setNotice(msg); window.setTimeout(()=>setNotice(""),4500); };','''const say = msg => { setNotice(msg); window.setTimeout(()=>setNotice(""),4500); };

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
  }''')
# store form submit state and SQL fields already add logo_url column
s=s.replace('else { say("تم إرسال المحل للمراجعة. سيظهر بعد موافقة الإدارة."); setStoreForm({name:"",category:"سوبر ماركت",phone:"",address:"",description:""}); loadProfile(); }','else { say("تم إرسال المحل للمراجعة. سيظهر بعد موافقة الإدارة."); setStoreForm({name:"",category:"سوبر ماركت",phone:"",address:"",description:"",logo_url:""}); loadProfile(); }')
# product insert remains productForm with image_url
# rpc add payment method
s=s.replace('p_notes:checkout.notes,p_lat:checkout.lat,p_lng:checkout.lng});','p_notes:checkout.notes,p_lat:checkout.lat,p_lng:checkout.lng,p_payment_method:checkout.payment_method});')
# store registration image control
s=s.replace('<Field label="وصف مختصر"><textarea value={storeForm.description} onChange={e=>setStoreForm({...storeForm,description:e.target.value})}/></Field>\n        <button className="primary full"', '<Field label="وصف مختصر"><textarea value={storeForm.description} onChange={e=>setStoreForm({...storeForm,description:e.target.value})}/></Field>\n        <Field label="صورة أو لوجو المحل (اختياري)"><input type="file" accept="image/*" onChange={e=>handleImageUpload(e.target.files?.[0],"stores",setStoreForm,"logo_url")}/></Field>{storeForm.logo_url&&<img className="upload-preview" src={storeForm.logo_url} alt="معاينة لوجو المحل"/>}\n        <button className="primary full"')
# checkout payment selector
s=s.replace('<Field label="ملاحظات (اختياري)"><textarea value={checkout.notes} onChange={e=>setCheckout({...checkout,notes:e.target.value})}/></Field><button className="primary full"', '<Field label="طريقة الدفع"><select value={checkout.payment_method} onChange={e=>setCheckout({...checkout,payment_method:e.target.value})}><option value="cash">الدفع نقدًا عند الاستلام</option><option value="vodafone_cash">فودافون كاش (تحويل يدوي)</option><option value="etisalat_cash">اتصالات كاش (تحويل يدوي)</option><option value="instapay">إنستاباي (تحويل يدوي)</option></select></Field><p className="hint">الدفع بالمحافظ أو إنستاباي تحويل يدوي؛ تأكد من بيانات الدفع مع المحل قبل التحويل. الدفع الإلكتروني الآلي غير مربوط حاليًا.</p><Field label="ملاحظات (اختياري)"><textarea value={checkout.notes} onChange={e=>setCheckout({...checkout,notes:e.target.value})}/></Field><button className="primary full"')
# show logo in cards/detail
s=s.replace('<div className="store-cover">{s.category==="مطاعم"?', '<div className="store-cover">{s.logo_url?<img src={s.logo_url} alt={s.name}/>:s.category==="مطاعم"?')
s=s.replace('<div className="store-cover large">🛒</div>', '<div className="store-cover large">{store.logo_url?<img src={store.logo_url} alt={store.name}/>:"🛒"}</div>')
# OwnerDashboard props upload callback
s=s.replace('reload={loadOwnerOrders}/>}</section>}', 'reload={loadOwnerOrders} uploadImage={(file,folder,setter,field)=>handleImageUpload(file,folder,setter,field)}/>}</section>}')
# modify component signature and product input
s=s.replace('function OwnerDashboard({stores,allProducts,selectedStore,setSelectedStore,productForm,setProductForm,addProduct,toggleProduct,orders,changeOrderStatus,reload}){','function OwnerDashboard({stores,allProducts,selectedStore,setSelectedStore,productForm,setProductForm,addProduct,toggleProduct,orders,changeOrderStatus,reload,uploadImage}){')
s=s.replace('<Field label="رابط صورة المنتج (اختياري)"><input type="url" placeholder="https://..." value={productForm.image_url} onChange={e=>setProductForm({...productForm,image_url:e.target.value})}/></Field>', '<Field label="رفع صورة المنتج من الموبايل (اختياري)"><input type="file" accept="image/*" onChange={e=>uploadImage(e.target.files?.[0],"products",setProductForm,"image_url")}/></Field>{productForm.image_url&&<img className="upload-preview" src={productForm.image_url} alt="معاينة صورة المنتج"/>}')
# Store image display in cards uses nested ternary, JSX should parse
# payment method display in order card
s=s.replace('<p>📍 {o.delivery_address} • ☎ {o.phone}</p>', '<p>📍 {o.delivery_address} • ☎ {o.phone}</p>{o.payment_method&&<p>💳 طريقة الدفع: {({cash:"نقدًا عند الاستلام",vodafone_cash:"فودافون كاش",etisalat_cash:"اتصالات كاش",instapay:"إنستاباي"})[o.payment_method]||o.payment_method}</p>}')
p.write_text(s)
