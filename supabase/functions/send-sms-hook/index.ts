// supabase/functions/send-sms-hook/index.ts
//
// Supabase Auth "Send SMS" hook. Auth creates the one-time code and calls
// this function instead of its built-in SMS provider. We then deliver the
// code the way the person chose in the app:
//
//   * SMS          -> Twilio Messages API
//   * Phone call   -> Twilio Calls API, a voice reads the digits out twice
//
// The app records the choice with the set_otp_channel() database function
// just before it asks Auth for a code. We read that choice here (it is only
// honoured for 10 minutes). With no choice on record we send an SMS. If a
// call cannot be placed we fall back to an SMS so the person still gets in.
//
// Email codes do not come through here: Supabase Auth sends those itself
// using the Magic Link and Confirm signup email templates.
//
// Secrets (supabase secrets set ...):
//   SEND_SMS_HOOK_SECRET          from Auth > Hooks, looks like v1,whsec_...
//   TWILIO_ACCOUNT_SID
//   TWILIO_AUTH_TOKEN
//   TWILIO_SMS_FROM               Twilio number (+1...) or a registered sender ID
//   TWILIO_MESSAGING_SERVICE_SID  optional, used instead of TWILIO_SMS_FROM
//   TWILIO_VOICE_FROM             a voice-capable Twilio number, needed for calls
//   OTP_APP_NAME                  optional, defaults to CoopIQ
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided automatically.
//
// Deploy with --no-verify-jwt: Auth signs the request with the hook secret,
// not with a user token, and the signature is checked below.

import { Webhook } from "https://esm.sh/standardwebhooks@1.0.0";
import { createClient } from "jsr:@supabase/supabase-js@2";

const env = (k: string) => Deno.env.get(k) ?? "";

const HOOK_SECRET = env("SEND_SMS_HOOK_SECRET").replace("v1,whsec_", "");
const TWILIO_SID = env("TWILIO_ACCOUNT_SID");
const TWILIO_TOKEN = env("TWILIO_AUTH_TOKEN");
const SMS_FROM = env("TWILIO_SMS_FROM");
const MESSAGING_SID = env("TWILIO_MESSAGING_SERVICE_SID");
const VOICE_FROM = env("TWILIO_VOICE_FROM");
const APP_NAME = env("OTP_APP_NAME") || "CoopIQ";

// How long a "call me" choice stays valid.
const CHOICE_TTL_MS = 10 * 60 * 1000;

const admin = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), {
  auth: { persistSession: false, autoRefreshToken: false },
});

type Channel = "sms" | "voice";

interface SmsHookEvent {
  user?: { id?: string; phone?: string };
  sms?: { otp?: string; phone?: string };
}

const digitsOnly = (s: string) => s.replace(/\D/g, "");

// Never log a full phone number.
const masked = (digits: string) => `***${digits.slice(-3)}`;

function hookError(status: number, message: string): Response {
  return new Response(JSON.stringify({ error: { http_code: status, message } }), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

async function chosenChannel(digits: string): Promise<Channel> {
  const since = new Date(Date.now() - CHOICE_TTL_MS).toISOString();
  const { data, error } = await admin
    .from("otp_channel_prefs")
    .select("channel")
    .eq("phone", digits)
    .gte("updated_at", since)
    .maybeSingle();
  if (error) {
    console.error("[send-sms-hook] could not read the delivery choice:", error.message);
    return "sms";
  }
  return data?.channel === "voice" ? "voice" : "sms";
}

async function twilio(path: string, form: Record<string, string>): Promise<void> {
  const res = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${TWILIO_SID}/${path}`, {
    method: "POST",
    headers: {
      Authorization: "Basic " + btoa(`${TWILIO_SID}:${TWILIO_TOKEN}`),
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams(form),
  });
  if (!res.ok) {
    const text = await res.text();
    throw new Error(`Twilio ${path} returned ${res.status}: ${text.slice(0, 300)}`);
  }
}

async function sendSms(to: string, otp: string): Promise<void> {
  const form: Record<string, string> = {
    To: to,
    Body: `${otp} is your ${APP_NAME} code. Do not share it with anyone.`,
  };
  if (MESSAGING_SID) {
    form.MessagingServiceSid = MESSAGING_SID;
  } else {
    form.From = SMS_FROM;
  }
  await twilio("Messages.json", form);
}

async function placeCall(to: string, otp: string): Promise<void> {
  // "1, 2, 3, 4, 5, 6" makes the voice pause between digits.
  const code = otp.split("").join(", ");
  const say = (text: string) => `<Say language="en-GB">${text}</Say>`;
  const twiml =
    "<Response>" +
    '<Pause length="1"/>' +
    say(`Hello. This is ${APP_NAME}. Your code is: ${code}.`) +
    '<Pause length="1"/>' +
    say(`Again, your code is: ${code}.`) +
    '<Pause length="1"/>' +
    say("Goodbye.") +
    "</Response>";
  await twilio("Calls.json", { To: to, From: VOICE_FROM, Twiml: twiml });
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return hookError(405, "Method not allowed");

  if (!HOOK_SECRET || !TWILIO_SID || !TWILIO_TOKEN || !(SMS_FROM || MESSAGING_SID)) {
    console.error("[send-sms-hook] missing secrets: set the hook secret and the Twilio settings");
    return hookError(500, "Text messages are not set up yet.");
  }

  const payload = await req.text();
  let event: SmsHookEvent;
  try {
    event = new Webhook(HOOK_SECRET).verify(payload, Object.fromEntries(req.headers)) as SmsHookEvent;
  } catch (_) {
    return hookError(401, "Invalid hook signature");
  }

  const digits = digitsOnly(event.sms?.phone || event.user?.phone || "");
  const otp = (event.sms?.otp ?? "").trim();
  if (digits.length < 8 || !/^\d{4,10}$/.test(otp)) {
    return hookError(400, "The request had no phone number or code.");
  }
  const to = `+${digits}`;
  const channel = await chosenChannel(digits);

  try {
    if (channel === "voice" && VOICE_FROM) {
      try {
        await placeCall(to, otp);
        console.log(`[send-sms-hook] call placed to ${masked(digits)}`);
      } catch (e) {
        console.error(`[send-sms-hook] call to ${masked(digits)} failed, sending SMS instead:`, e);
        await sendSms(to, otp);
      }
    } else {
      if (channel === "voice") {
        console.warn("[send-sms-hook] TWILIO_VOICE_FROM is not set, sending SMS instead of a call");
      }
      await sendSms(to, otp);
      console.log(`[send-sms-hook] SMS sent to ${masked(digits)}`);
    }
  } catch (e) {
    console.error(`[send-sms-hook] could not deliver the code to ${masked(digits)}:`, e);
    return hookError(500, "We could not send your code. Please try again in a minute.");
  }

  return new Response("{}", { status: 200, headers: { "Content-Type": "application/json" } });
});
