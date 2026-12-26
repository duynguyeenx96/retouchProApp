# ADR-0067: On the iPhone, exports go into Photos

Date: 2026-12-26. Status: accepted.

## Context

Exports on the iPhone went into the app's own folder, which nobody can open there, and had to
be shared out of it. They also carried the time the photo was taken, so that Photos put them
far back in the library. The user wants them in Photos, as the newest.

## Decision

- On the iPhone every finished photo is put into the photo library as soon as it is written.
  There is no option for it: the phone is for few steps (ADR-0054). The right to add photos
  is asked for before the first photo is rendered; without it nothing is exported.
- **The file has none of the original's camera information**, and the time of the export as
  its time. The library entry gets the same time.
- A copy stays in the app's folder, for "Chia sẻ" and to recognise a photo that was exported
  and has not changed since. Such a photo is not put into Photos twice, unless it was deleted
  there and the app may look.
- On the Mac nothing changes: a folder, and the camera's information without places and
  serial numbers.

## Consequences

- Photos already in the app's folder from before are rendered again when exported again.
- "Ghi đè" replaces the app's copy. The earlier version stays in Photos: removing it would
  ask the user each time.
