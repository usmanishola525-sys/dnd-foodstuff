ALTER TABLE public.products ADD COLUMN IF NOT EXISTS image_url text;
INSERT INTO storage.buckets (id,name,public,file_size_limit,allowed_mime_types) VALUES ('product-images','product-images',true,5242880,ARRAY['image/jpeg','image/png','image/webp']) ON CONFLICT (id) DO UPDATE SET public=true,file_size_limit=5242880,allowed_mime_types=ARRAY['image/jpeg','image/png','image/webp'];
DROP POLICY IF EXISTS "Public can view DND product images" ON storage.objects;
CREATE POLICY "Public can view DND product images" ON storage.objects FOR SELECT USING (bucket_id='product-images');
DROP POLICY IF EXISTS "DND admins upload product images" ON storage.objects;
CREATE POLICY "DND admins upload product images" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id='product-images' AND EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));
DROP POLICY IF EXISTS "DND admins update product images" ON storage.objects;
CREATE POLICY "DND admins update product images" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id='product-images' AND EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())) WITH CHECK (bucket_id='product-images' AND EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));
DROP POLICY IF EXISTS "DND admins delete product images" ON storage.objects;
CREATE POLICY "DND admins delete product images" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='product-images' AND EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));
CREATE TABLE IF NOT EXISTS public.customer_messages (id uuid PRIMARY KEY DEFAULT gen_random_uuid(),visitor_id text NOT NULL,customer_name text,customer_phone text,sender text NOT NULL CHECK(sender IN ('customer','admin')),message text NOT NULL CHECK(char_length(trim(message)) BETWEEN 1 AND 2000),created_at timestamptz NOT NULL DEFAULT now());
CREATE INDEX IF NOT EXISTS customer_messages_visitor_created_idx ON public.customer_messages(visitor_id,created_at);
ALTER TABLE public.customer_messages ENABLE ROW LEVEL SECURITY;
GRANT SELECT,INSERT ON public.customer_messages TO authenticated;
DROP POLICY IF EXISTS "DND admins read customer messages" ON public.customer_messages;
CREATE POLICY "DND admins read customer messages" ON public.customer_messages FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));
DROP POLICY IF EXISTS "DND admins reply to customers" ON public.customer_messages;
CREATE POLICY "DND admins reply to customers" ON public.customer_messages FOR INSERT TO authenticated WITH CHECK(sender='admin' AND EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));
CREATE OR REPLACE FUNCTION public.send_customer_chat(p_visitor_id text,p_customer_name text,p_customer_phone text,p_message text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE new_id uuid;
BEGIN
 IF p_visitor_id IS NULL OR char_length(p_visitor_id) NOT BETWEEN 10 AND 100 THEN RAISE EXCEPTION 'Invalid chat session'; END IF;
 IF p_message IS NULL OR char_length(trim(p_message)) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Message must be 1 to 2000 characters'; END IF;
 INSERT INTO public.customer_messages(visitor_id,customer_name,customer_phone,sender,message) VALUES(p_visitor_id,left(nullif(trim(p_customer_name),''),120),left(nullif(trim(p_customer_phone),''),30),'customer',trim(p_message)) RETURNING id INTO new_id;
 RETURN new_id;
END; $$;
CREATE OR REPLACE FUNCTION public.get_customer_chat(p_visitor_id text) RETURNS TABLE(sender text,message text,created_at timestamptz) LANGUAGE sql SECURITY DEFINER SET search_path=public AS $$
 SELECT m.sender,m.message,m.created_at FROM public.customer_messages m WHERE m.visitor_id=p_visitor_id ORDER BY m.created_at ASC LIMIT 100;
$$;
REVOKE ALL ON FUNCTION public.send_customer_chat(text,text,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_customer_chat(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.send_customer_chat(text,text,text,text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_customer_chat(text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';