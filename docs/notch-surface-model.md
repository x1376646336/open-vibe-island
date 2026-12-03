# Notch Surface Model

The island now separates layout from content surface:

- `closed`: collapsed notch only
- `opened + sessionList`: manual browsing of attached sessions
- `opened + approvalCard`: auto-expanded approval interaction
- `opened + questionCard`: auto-expanded question interaction
- `opened + completionCard`: auto-expanded finished-task reminder

Routing rules:

- manual click or hover opens `sessionList`
- `permissionRequested` opens `approvalCard`
- `questionAsked` opens `questionCard`
- `sessionCompleted` opens `completionCard`

Prompt queue:

- Approval and question cards outrank completion reminders. They are not hidden when that session's terminal is already frontmost, and they can replace an open session list.
- A completion reminder waits until the session list closes. It stays quiet when that session is already focused, and a later turn can still notify after an earlier completion.
- Click-outside does not dismiss the island while a decision is unanswered. This is on by default.
- A turn completion does not clear an unanswered approval or question. Session teardown still does.
- Codex desktop turn end opens a completion card. Closing the thread still ends the session.
- Open Codex.app threads stay in the session list while the app is running, including idle threads. Archive or thread-close removes a row. A single missed running-app probe does not clear the list.

Auto-expanded cards are temporary surfaces:

- they auto-collapse after a short timeout
- they also collapse when the pointer leaves the card after first hover
- they are not rendered as inline actions inside the session list

This keeps the session list focused on navigation while question and approval
flows use dedicated notification surfaces.

The main DEV window is now a dedicated debug harness for these surfaces. It
drives inline mock previews for the session list plus approval, question, and
completion cards, and it can mirror the currently selected mock onto the real
island overlay for visual inspection.
