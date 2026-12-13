# The Squash Community

A small website structure for The Squash Community that needs no build step. The page is built from separate JavaScript elements, while `app.js` connects them and `config.js` controls which elements are displayed. The public guest book uses the Supabase JavaScript client from a CDN.

## Folder guide

- `index.html` — the page shell and the places where the elements appear.
- `styles.css` — shared colours, layout, and responsive styling.
- `app.js` — connects the elements and handles section and page navigation.
- `config.js` — the on/off switches and the section and page names.
- `elements/title/` — the website name. The live title uses the blue-and-lime Club design; its four alternate Club colour/layout concepts remain in the admin design tests.
- `elements/section/` — the Squash, Racketball, Juniors, and Events tabs.
- `elements/tabs/` — the tabs for pages within the selected section.
- `elements/login/` — a link to the member-area sign-in.
- `elements/signup/` — a link to member account creation.
- `assets/brand/` — the [Karakal Tec Pro Elite product photo](https://www.directsportseshop.co.uk/karakal-tec-pro-elite-squash-racket-8B17), approved for sponsorship promotion and used in the Admin title concepts. The transparent PNG is used on the site; the source JPEG is retained here.
- `pages/` — the content shown for the selected page. Squash pages have their own files in `pages/squash/`, junior pages in `pages/juniors/`, Events pages in `pages/events/`, and Racketball Night in `pages/racketball/`; the About page includes its public guest book. `pages/page-content.js` connects each selected tab to its page file.
- `enabledElements` in `config.js` — on/off switches for all of the above.

## Add or edit page content

Open `config.js` to change the section and page labels or switch elements on and off. Squash opens on About by default. Event content is in `pages/events/curry-shield.js` and `pages/events/club-championships.js`.

The public guest book stores messages in Supabase and displays new messages immediately. Visitors can sign with a name; signed-in members are identified using their account display name. Administrators can delete messages. Before using it, run `loginsystem/supabase/migrations/023_public_guestbook.sql` in the Supabase SQL Editor after the existing migrations. The guest book escapes user-submitted text and limits names to 60 characters and messages to 500 characters.

Coach-created session pages work differently: each tab of a coach's spreadsheet lists the standard session fields in column B with values in column C. The Admin **Mark's sessions** button copies Mark's tabs into the `community_coach_sessions` table (migration 052), and the site adds one tab per saved session in the Racketball section after Racketball Night, rendered from the stored values by `pages/racketball/coach-session.js`. Editors only change column C values; an administrator re-runs the button after edits. Optional detail rows (`When details`, `Cost details`, `Coach details`) supply the small notes under the When, Cost and Coach boxes; without them, a second line in the main value is used as the note.

## View the website

Because this site uses JavaScript modules and loads sign-in and guest-book configuration from the sibling `loginsystem/` folder, serve the project root rather than this folder by itself. In VS Code, open the repository root and use Live Server on its root `index.html`; it redirects to `Public/index.html`. If Node.js is installed, open a terminal in this folder and run:

```text
node preview.js
```

Then visit `http://localhost:8000` in your browser. The preview server serves the repository root and uses only Node.js built-in features; it does not install packages. If Python is installed instead, run `python -m http.server 8000` from the repository root.

The published public site is `https://communitysquash.github.io/squash/Public/index.html`. The repository root redirects to this page.

## Accounts

The public site's log-in and sign-up buttons open the corresponding forms in `../loginsystem/`. Supabase handles authentication there. A member can sign in before their account is linked to a competition player profile; profile linking is only needed for personal competition details.
