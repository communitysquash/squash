import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    console.error("Shout notification function is missing Supabase configuration.");
    return jsonResponse({ error: "Notification service is not configured" }, 503);
  }

  const authorization = request.headers.get("Authorization");
  if (!authorization) {
    return jsonResponse({ error: "Authentication required" }, 401);
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData.user) {
    return jsonResponse({ error: "Authentication required" }, 401);
  }

  let shoutId: string;
  try {
    const body = await request.json();
    shoutId = body?.shout_id;
  } catch {
    return jsonResponse({ error: "A shout ID is required" }, 400);
  }
  if (!shoutId || typeof shoutId !== "string") {
    return jsonResponse({ error: "A shout ID is required" }, 400);
  }

  const serviceClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: shout, error: shoutError } = await serviceClient
    .from("community_profile_shouts")
    .select("shout_id, target_player_key, author_user_id")
    .eq("shout_id", shoutId)
    .maybeSingle();
  if (shoutError) {
    console.error("Shout lookup failed:", shoutError.message);
    return jsonResponse({ error: "The message could not be checked" }, 500);
  }
  if (!shout || shout.author_user_id !== userData.user.id) {
    return jsonResponse({ error: "Message not found" }, 404);
  }

  const { data: notification, error: queueError } = await serviceClient
    .from("community_shout_email_queue")
    .select("notification_id, recipient_user_id, status")
    .eq("shout_id", shoutId)
    .in("status", ["pending", "failed"])
    .maybeSingle();
  if (queueError) {
    console.error("Shout notification queue lookup failed:", queueError.message);
    return jsonResponse({ error: "The notification could not be checked" }, 500);
  }
  if (!notification) return jsonResponse({ status: "skipped" });

  const resendApiKey = Deno.env.get("RESEND_API_KEY");
  const emailFrom = Deno.env.get("SHOUT_EMAIL_FROM");
  const siteUrl = Deno.env.get("SITE_URL");
  if (!resendApiKey || !emailFrom || !siteUrl) {
    console.error("Shout email function is missing required email-provider configuration.");
    return jsonResponse({ error: "Email delivery is not configured" }, 503);
  }

  const { data: claimedNotification, error: claimError } = await serviceClient
    .from("community_shout_email_queue")
    .update({ status: "processing", last_error: null })
    .eq("notification_id", notification.notification_id)
    .eq("status", notification.status)
    .select("notification_id, recipient_user_id")
    .maybeSingle();
  if (claimError) {
    console.error("Shout notification claim failed:", claimError.message);
    return jsonResponse({ error: "The notification could not be claimed" }, 500);
  }
  if (!claimedNotification) return jsonResponse({ status: "already-processing" });

  const failNotification = async (message: string) => {
    const { error } = await serviceClient
      .from("community_shout_email_queue")
      .update({ status: "failed", last_error: message.slice(0, 500) })
      .eq("notification_id", claimedNotification.notification_id);
    if (error) console.error("Could not record email delivery failure:", error.message);
  };

  const [{ data: recipientData, error: recipientError }, { data: profile, error: profileError }, { data: shoutContent, error: contentError }] =
    await Promise.all([
      serviceClient.auth.admin.getUserById(claimedNotification.recipient_user_id),
      serviceClient
        .from("member_profiles")
        .select("player_key, shout_email_notifications")
        .eq("user_id", claimedNotification.recipient_user_id)
        .maybeSingle(),
      serviceClient
        .from("community_profile_shouts")
        .select("body, target_player_key")
        .eq("shout_id", shoutId)
        .maybeSingle(),
    ]);

  if (recipientError || profileError || contentError || !shoutContent) {
    const message = "Could not load the notification recipient or message";
    await failNotification(message);
    console.error(message, recipientError || profileError || contentError);
    return jsonResponse({ error: message }, 500);
  }
  if (
    !profile ||
    !profile.shout_email_notifications ||
    profile.player_key !== shoutContent.target_player_key ||
    !recipientData.user?.email
  ) {
    const { error } = await serviceClient
      .from("community_shout_email_queue")
      .delete()
      .eq("notification_id", claimedNotification.notification_id);
    if (error) {
      console.error("Could not remove opted-out shout notification:", error.message);
      return jsonResponse({ error: "Notification preference could not be checked" }, 500);
    }
    return jsonResponse({ status: "skipped" });
  }

  const emailBody = [
    "You received a new message on your Squash Community player profile.",
    "",
    shoutContent.body,
    "",
    `Visit ${siteUrl} to view your profile.`,
    "",
    "You can turn off these emails in Members > My Account.",
  ].join("\n");
  let deliveryResponse: Response;
  try {
    deliveryResponse = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${resendApiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        from: emailFrom,
        to: [recipientData.user.email],
        subject: "New message on your Squash Community profile",
        text: emailBody,
      }),
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : "Email provider request failed";
    await failNotification(message);
    console.error("Shout email provider request failed:", message);
    return jsonResponse({ error: "Email provider request failed" }, 502);
  }

  if (!deliveryResponse.ok) {
    const responseText = await deliveryResponse.text();
    await failNotification(`Email provider returned ${deliveryResponse.status}: ${responseText}`);
    console.error("Shout email provider rejected the request:", deliveryResponse.status);
    return jsonResponse({ error: "Email provider rejected the notification" }, 502);
  }

  const { error: sentError } = await serviceClient
    .from("community_shout_email_queue")
    .update({ status: "sent", sent_at: new Date().toISOString(), last_error: null })
    .eq("notification_id", claimedNotification.notification_id);
  if (sentError) {
    console.error("Email sent but queue status update failed:", sentError.message);
    return jsonResponse({ error: "Email sent but delivery status could not be saved" }, 500);
  }
  return jsonResponse({ status: "sent" });
});
