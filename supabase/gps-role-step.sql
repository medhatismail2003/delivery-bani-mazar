-- شغّل هذا الملف وحده أولًا، ثم شغّل gps-migration.sql في استعلام منفصل.
alter type public.user_role add value if not exists 'courier';;
