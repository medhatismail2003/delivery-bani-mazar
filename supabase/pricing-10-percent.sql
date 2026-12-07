-- دليفري بني مزار: حفظ سعر المحل الأصلي منفصلًا عن سعر البيع شامل نسبة المنصة.
-- شغّل هذا الملف مرة واحدة في Supabase SQL Editor قبل نشر نسخة التطبيق الجديدة.

alter table public.products
  add column if not exists original_price numeric(12,2);

-- حفظ الأسعار الحالية كما هي دون رفعها أو تغييرها.
update public.products
set original_price = price
where original_price is null;

comment on column public.products.original_price is
  'سعر المنتج الأصلي لدى المحل قبل إضافة نسبة منصة دليفري بني مزار';
comment on column public.products.price is
  'سعر البيع النهائي الظاهر للعميل ويشمل نسبة المنصة';
