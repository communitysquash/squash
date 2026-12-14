import { escapeHtml } from "../../../shared/html.js";


export async function getAvatarUrl(supabase, objectPath) {
  const { data, error } = await supabase.storage
    .from("community-avatars")
    .createSignedUrl(objectPath, 3600);
  if (error) {
    console.error("Approved avatar could not be loaded:", error.message);
    return null;
  }
  return data.signedUrl;
}

