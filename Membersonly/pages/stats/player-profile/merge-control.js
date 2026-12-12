import { escapeHtml } from "./utils.js";

/**
 * Renders the administrator-only Merge toggle button.
 */
export function renderMergeButton() {
  return `<button class="button button-outline profile-merge-open" type="button" aria-expanded="false" aria-controls="profile-merge-form">Merge</button>`;
}

/**
 * Renders the administrator-only player profile merge panel (hidden until Merge is pressed).
 */
export function renderMergePanel(profile) {
  return `
    <div class="player-profile-merge">
      <form id="profile-merge-form" class="profile-merge-form account-form" data-current-player-key="${escapeHtml(profile.player_key)}" data-current-player-name="${escapeHtml(profile.player_name)}" hidden>
        <p class="member-copy">Choose another player profile and choose which profile name to keep. Administrators can undo recent merges from the Admin page.</p>
        <label><span>Profile to merge</span><select name="other_player_key" required><option value="">Loading player profiles…</option></select></label>
        <label><span>Profile to keep</span><select name="keep_player_key" required><option value="${escapeHtml(profile.player_key)}">${escapeHtml(profile.player_name)} (this profile)</option></select></label>
        <button class="button button-outline profile-merge-not-same" type="button">Not the same person</button>
        <button class="button button-primary" type="submit">Merge results</button>
        <p class="account-form-status member-note" role="status" aria-live="polite"></p>
      </form>
    </div>
  `;
}

export async function handleMergeOpen(supabase, page, mergeButton, setStatus) {
  const form = page.querySelector(".profile-merge-form");
  if (!form) return;

  const isExpanded = mergeButton.getAttribute("aria-expanded") === "true";
  if (isExpanded) {
    mergeButton.setAttribute("aria-expanded", "false");
    form.hidden = true;
    return;
  }

  mergeButton.setAttribute("aria-expanded", "true");
  form.hidden = false;

  if (form.dataset.loaded === "true") {
    return;
  }

  mergeButton.disabled = true;
  let candidatesResult;
  try {
    candidatesResult = await supabase.rpc("admin_list_player_merge_candidates");
  } catch (requestError) {
    console.error("Player merge candidates load failed:", requestError);
    setStatus(form, "Player profiles could not be loaded. Check your connection and try again.", true);
    mergeButton.disabled = false;
    return;
  }
  const { data: players, error } = candidatesResult;
  if (error) {
    console.error("Player merge candidates load failed:", error.message);
    setStatus(form, `Player profiles could not be loaded: ${error.message}`, true);
    mergeButton.disabled = false;
    return;
  }
  const otherSelect = form.elements.other_player_key;
  otherSelect.replaceChildren(new Option("Choose a player profile", ""));
  for (const candidate of players || []) {
    if (candidate.player_key === form.dataset.currentPlayerKey) {
      continue;
    }
    otherSelect.add(new Option(
      `${candidate.player_name} (${candidate.player_key})`,
      candidate.player_key,
    ));
  }
  otherSelect.onchange = () => {
    const keepSelect = form.elements.keep_player_key;
    const currentOption = new Option(
      `${form.dataset.currentPlayerName} (this profile)`,
      form.dataset.currentPlayerKey,
    );
    keepSelect.replaceChildren(currentOption);
    const selectedOption = otherSelect.selectedOptions[0];
    if (otherSelect.value) {
      keepSelect.add(new Option(
        `${selectedOption.textContent} (selected profile)`,
        selectedOption.value,
      ));
    }
  };
  form.dataset.loaded = "true";
  mergeButton.disabled = false;
}

export async function handleMergeNotSame(supabase, notSameButton, setStatus) {
  const form = notSameButton.closest(".profile-merge-form");
  const otherKey = form?.elements.other_player_key.value;
  if (!otherKey) {
    setStatus(form, "Choose another profile first.", true);
    return;
  }
  notSameButton.disabled = true;
  let result;
  try {
    result = await supabase.rpc("admin_mark_player_names_not_same", {
      first_player_key: form.dataset.currentPlayerKey,
      second_player_key: otherKey,
    });
  } catch (requestError) {
    console.error("Player name exclusion failed:", requestError);
    setStatus(form, "That pair could not be marked as different people. Try again.", true);
    notSameButton.disabled = false;
    return;
  }
  if (result.error) {
    console.error("Player name exclusion failed:", result.error.message);
    setStatus(form, `That pair could not be marked as different people: ${result.error.message}`, true);
    notSameButton.disabled = false;
    return;
  }
  setStatus(form, "These names will no longer be suggested as a match.");
}

export async function handleMergeSubmit(supabase, mergeForm, setStatus, onProfileMerge) {
  const sourceKey = mergeForm.elements.other_player_key.value;
  const keepKey = mergeForm.elements.keep_player_key.value;
  const currentKey = mergeForm.dataset.currentPlayerKey;
  const button = mergeForm.querySelector('[type="submit"]');
  if (!sourceKey || !keepKey || sourceKey === keepKey) {
    setStatus(mergeForm, "Choose another profile and the profile to keep.", true);
    return;
  }
  if (!window.confirm("Merge all results from the selected profile into the profile to keep? Administrators can undo this from the Admin page.")) {
    return;
  }
  button.disabled = true;
  let result;
  try {
    result = await supabase.rpc("admin_merge_player_profiles", {
      source_player_key: keepKey === currentKey ? sourceKey : currentKey,
      keep_player_key: keepKey,
    });
  } catch (requestError) {
    console.error("Player profile merge failed:", requestError);
    setStatus(mergeForm, "The player profiles could not be merged. Check your connection and try again.", true);
    button.disabled = false;
    return;
  }
  if (result.error) {
    console.error("Player profile merge failed:", result.error.message);
    setStatus(mergeForm, `The player profiles could not be merged: ${result.error.message}`, true);
    button.disabled = false;
    return;
  }
  await onProfileMerge(result.data || keepKey);
}
