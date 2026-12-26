DND FOODSTUFF & PALM OIL — CONSOLIDATED PROJECT HANDOVER
Owner: DND Multipurpose Company Ltd.
Location: Ado-Ekiti, Ekiti State, Nigeria
Theme: Green and white

WHAT IS INCLUDED
- index.html: responsive customer-facing catalogue and order-basket preview.
- admin.html: Supabase email/password sign-in, owner authorization via admin_users, product creation, product listing, and stock quantity updates.
- supabase-config.js: your DND-Foodstuff project URL and browser-safe publishable key.
- OWNER-VERIFICATION.sql: safe checks to confirm your Auth user and admin_users registration.
- RELEASE-STATUS.txt: what is and is not live yet.

EXISTING PROJECT SETTINGS RETAINED
Supabase project: https://palatmcjvrgtkgtmdkdo.supabase.co
The public publishable key is configured in supabase-config.js. It is designed for browser use. NEVER put a Supabase secret/service_role key or database password in website files, screenshots, chat, or GitHub.

OWNER ACCESS CHECK
1. In Supabase, open Authentication → Users and confirm the exact email used to sign in.
2. Open SQL Editor and run OWNER-VERIFICATION.sql.
3. The query should return your Auth user and show is_admin = true.
4. Open admin.html on the deployed site and sign in with that Auth email/password.
5. Add one test product, then update its stock quantity. Confirm both changes appear in the Products table.

PUBLISHING
Upload the contents of this folder (not the ZIP itself) to your chosen static host, such as Vercel. Keep index.html, admin.html, and supabase-config.js together in the same site root. No domain purchase is required to test on a host-provided URL.

IMPORTANT CURRENT LIMITATIONS
This is a connected starter release, not a completed live-commerce deployment. The basket currently prepares a summary only; it does not write orders to Supabase. Card payments are not activated. Do not collect card details yourself or mark transfers paid without verification. WhatsApp order submission needs the official DND Foodstuff WhatsApp number confirmed. Rider GPS, live map, chat/calls, dispatch partner APIs, and customer notifications are not live yet.

NEXT BUILD STAGES
A. Confirm owner access and product CRUD on the deployed host.
B. Add customer/order creation through a server-side Supabase RPC or Edge Function with validation and abuse protection.
C. Add Paystack or Flutterwave server-side initialization and verified payment webhooks; provider secret keys stay in Supabase Edge Function secrets.
D. Add rider profiles/roles, delivery assignment, location permissions, realtime GPS, map provider key, customer tracking and secure messaging.
E. Add supplier purchasing, expenses, stock movement ledger, analytics, exports, and staff permissions.

Keep this Supabase project separate from DND PowerWatch. The publishable key may be exposed in the browser; secret keys must never be exposed.
