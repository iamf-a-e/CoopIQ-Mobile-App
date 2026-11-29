# send-sms-hook

Delivers sign-in codes by SMS or by a phone call, whichever the person picked in
the app. Supabase Auth creates the code and calls this function through the
Send SMS hook; the function sends it with Twilio. Email codes are sent by
Supabase Auth itself and do not come through here.

## Twilio

1. Create a Twilio account and buy a number that can make voice calls. Check that
   Zambia (and any other country you serve) is enabled under
   Messaging > Settings > Geo permissions and Voice > Settings > Geo permissions.
2. For SMS you can send from that number, from a Messaging Service, or from an
   alphanumeric sender ID such as `CoopIQ` if Twilio supports it for Zambian
   networks. Register the sender ID with Twilio first if it asks you to.

## Deploy

```bash
supabase login
supabase link --project-ref bpimmhuezwuiobctzygd
supabase functions deploy send-sms-hook --no-verify-jwt
```

Then in the dashboard:

1. **Authentication > Providers > Phone**: turn Phone on. You do not need
   to pick an SMS provider, the hook replaces it.
2. **Authentication > Hooks > Add hook > Send SMS hook**: choose HTTPS, paste
   `https://bpimmhuezwuiobctzygd.supabase.co/functions/v1/send-sms-hook`,
   and click **Generate secret**. Copy the secret (it starts with `v1,whsec_`).
3. Set the secrets:

```bash
supabase secrets set \
  SEND_SMS_HOOK_SECRET='v1,whsec_...' \
  TWILIO_ACCOUNT_SID=AC... \
  TWILIO_AUTH_TOKEN=... \
  TWILIO_SMS_FROM=+1... \
  TWILIO_VOICE_FROM=+1...
```

`TWILIO_MESSAGING_SERVICE_SID` can be set instead of `TWILIO_SMS_FROM`.

4. Switch the options on in the app: add `"SMS_CODES_ENABLED": "true"` and
   `"CALL_CODES_ENABLED": "true"` to `config/env.json` and run the app again. Until then the app tells
   people that text and call codes are not working yet.

## How the choice reaches this function

The app calls `set_otp_channel(phone, 'sms' | 'voice')` just before it asks for a
code. The function reads that row from `otp_channel_prefs` (only if it is less
than 10 minutes old). No row means SMS. If a call fails, or no voice number is
set, it sends an SMS instead so nobody is locked out.

## Limits

Supabase Auth allows one code per phone number every 60 seconds and caps codes per
hour for the whole project (Authentication > Rate Limits). Raise the hourly cap
before launch: the default is low.
