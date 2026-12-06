# Connecting CoopIQ to Supabase

1. **Create the tables.** Supabase dashboard > SQL Editor > New query. Paste and run
   each file in `supabase/migrations/` in order, **one file per run**:
   1. `20261003000000_init.sql`
   2. `20261003120000_ai_usage.sql`
   3. `20261016000000_notifications.sql`
   4. `20261129000000_vet_marketplace_status.sql` (must run on its own, before the next one)
   5. `20261129000100_vet_marketplace.sql`
   6. `20261130000000_profiles_for_everyone.sql` (creates profiles for older accounts that have none)
   7. `20261206000000_money_records.sql` (record keeping for farmers and vets)

   On a project that already has the first six, run only 7.
   With the Supabase CLI, `supabase db push` runs them in order for you.

2. **Auth settings.** See "Sign-in codes" below. While developing, you can switch off
   "Confirm email" under Authentication > Providers > Email so password sign-ups log in
   straight away.

3. **Copy your keys.** Project Settings > API: the Project URL and the anon (public) key.
   Do not use the service_role key anywhere in the app.

4. **Create `config/env.json`** (copy `config/env.example.json`) and fill in the Project
   URL and anon key. It is in `.gitignore`, so each computer has its own. The app reads it
   when it starts, so you don't need any extra flags.

   The file is packed into the app, so put only public values in it. The URL and anon key
   are meant to be public. Never put the Gemini key or the service_role key there: the
   Gemini key belongs in the Edge Function's secrets.

5. **Run.**
   ```bash
   flutter pub get
   flutter run
   ```
   Values passed with `--dart-define` or `--dart-define-from-file` still win over the file,
   which is how `build.sh` sets them for the Vercel build.

6. **Make yourself an admin** (run in the SQL editor after you have signed in once):
   ```sql
   update public.profiles set role = 'admin' where email = 'you@example.com';
   -- or, for an account made with a phone code:
   update public.profiles set role = 'admin' where phone = '260971234567';
   ```
   Admins see **Profile > Admin** in the app, where they approve vets, confirm wallet
   top-ups and set the commission.

## Sign-in codes (SMS, phone call or email)

People sign in with a one-time code. They choose how it arrives: a text message, a phone
call that reads the code out, or an email. A new account is created on the first code,
and the app then asks for their name and whether they are a farmer or a vet. Email and
password sign-in still works for older accounts.

**Email codes**

1. Authentication > Providers > Email: enabled.
2. Authentication > Emails > Templates:
   - **Magic Link**: paste `supabase/email-templates/magic-link.html`,
     subject `Your CoopIQ code is {{ .Token }}`.
   - **Confirm sign up**: paste `supabase/email-templates/confirm-signup.html`,
     subject `Your CoopIQ code is {{ .Token }}`.
   Both must contain `{{ .Token }}`, or people get a link instead of a code.
3. Before launch, set up your own SMTP server under Authentication > Emails > SMTP
   Settings. Supabase's built-in email sender only allows a few emails an hour.

**SMS and phone-call codes**

These are off in the app until you switch them on. Until then, tapping Text or Call on
the sign-in screen says it is not working yet and points people to Email.

1. Authentication > Providers > Phone: enabled.
2. Deploy the `send-sms-hook` Edge Function and connect it as the Send SMS hook. It sends
   texts and places calls through Twilio. Full steps are in
   `supabase/functions/send-sms-hook/README.md`.
3. Authentication > Rate Limits: raise the hourly limit for SMS. The default is low.
4. Switch them on in the app by adding these to `config/env.json` and running again:
   ```json
   "SMS_CODES_ENABLED": "true",
   "CALL_CODES_ENABLED": "true"
   ```
   You can switch on only one of them, for example SMS before calls.

Codes are 6 digits by default. If you change the length for email codes, people type the
code and tap Continue: the app only submits by itself at 6 digits.

## Independent vets

Any signed-in user can apply to be a vet from **Profile > Register as a vet** (or by
choosing "I'm a vet" when they first sign in). They give a licence number and a photo of
their licence, where they work, which animals they treat and their own fees.

From then on the app shows them the vet layout instead of the farm tabs: **Home** (online
switch, new requests, jobs in progress, next visit, earnings and wallet), **Diagnose**,
**Jobs** (New, Active, Done), **Money** (Earnings and Wallet) and **Profile**. While the
application waits for approval, Home says so.

1. An admin opens **Profile > Admin > Vets**, checks the licence and approves.
2. The vet goes online from their Home (or the Jobs tab). Farmers can pick them by name in the
   Vet tab, or send a request to "any available vet". Open requests go to every approved,
   online vet who offers that service (and, for farm visits, covers the farm's province).
   The first to accept gets the job and the farmer's phone number.
3. The farmer pays the vet directly. When the vet marks the job done, CoopIQ's commission
   (15% by default) is taken from the vet's wallet.
4. Vets top up the wallet by mobile money and enter the transaction ID. An admin confirms
   it under **Admin > Top-ups**. A vet who owes more than the credit limit (K200 by
   default) cannot accept new requests until they top up.

Change the commission, credit limit and top-up instructions under **Admin > Settings**.
For one vet (for example CoopIQ's own vets), set a different commission from their page
in **Admin > Vets**.

Vets who had the old `agrovet` role keep it. That role still lets them see and update all
requests from the Supabase dashboard. To have them work through the app like everyone
else, ask them to register as vets and approve them.

## Record keeping

Farmers open **Farm records** from Home, or **Batch costs and sales** on the Flock tab.
They add what they spend (feed, medicine, antibiotics, vaccines, vitamins and boosters,
chicks, labour, transport and more) and what they earn from sales, optionally linked to a
batch, and see totals, where the money went and the cost per bird. Fees for finished
CoopIQ vet requests are added for them.

Vets see their earnings under **Money > Earnings**, and this month's total on Home. Fees from finished CoopIQ jobs and
CoopIQ's commission appear there by themselves; vets add medicine they sold, travel they
charged and their own costs to see what they really make.

## Quick test

- Sign in with a code, then check Table Editor > profiles for your row.
- Flock tab > Start a batch: a row appears in flocks and five rows in flock_vaccinations.
- Diagnose a photo: a row in diagnoses and the image in Storage > diagnosis-images/<your user id>/.
- Ask a question: two rows in chat_messages.
- With a second account, register as a vet, approve it as admin and go online. From the
  first account send a request to any available vet: the vet gets a notification and
  sees it under New. Accept it, then mark it done: a commission row appears in
  vet_wallet_entries.
