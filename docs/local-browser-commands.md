# Local browser commands

Use the wake word or Notch Bar for these commands. A successful match finishes in Tier 0 without a model turn. Searches still send the query to the chosen website, and signed-in pages use the browser's current account.

| Say | Result |
| --- | --- |
| “Look up C++ on GitHub” | Opens GitHub search for the literal `C++`. |
| “Search for coffee shops on Google Maps” | Opens a Maps search, not a generic Google search. |
| “Open YouTube and search for piano lessons” | Opens the results URL directly, without typing in a search field. |
| “Open my GitHub notifications” | Opens the notifications page, without reading or changing notifications. |
| “Switch to the third tab” or “Go to the last tab” | Sends one tab shortcut in a supported foreground browser. |

Search targets: Google, YouTube, GitHub, Reddit, Amazon, Wikipedia and Google Maps. Name the target before the query (“search Reddit for SwiftUI”) or after it (“find SwiftUI on Reddit”). The original direct searches such as “google SwiftUI” still work in trusted open sessions.

Named pages: YouTube subscriptions, history and Watch Later; GitHub notifications, pull requests and issues; Google Drive recent and starred.

Tab positions: 1–8 or last in Chrome, Brave, Edge and Firefox. “Ninth” is not “last.” The new tab shortcuts require a recognized foreground browser bundle, no secure input and Background Mode off.

## Boundaries

The compiler only builds a plan. It never launches an app, reads a selection, types, or sends keys. Final dispatch checks the live safety policy and reuses Benson's browser opener or guarded key path. Model-originated commands can't opt into this shortcut. Existing app/site launch, in-page find, dictation and bare “tab two” shortcuts remain separate.

The tab shortcut rechecks the foreground process and physical input revision before dispatch. A shortcut being posted does not prove that a tab exists. If navigation was dispatched but not confirmed, Benson stops instead of asking the model to try again. Local navigation feedback in model session context omits the URL and query; this does not change the browser’s own history or Benson’s command history. See [local effect checks](interaction-execution.md#local-non-text-effects).

If a request needs context, names conflicting targets, or asks for another effect (“search YouTube for cats and play the first result”), this path does nothing and leaves the complete command to normal handling. It never runs just the first part.
