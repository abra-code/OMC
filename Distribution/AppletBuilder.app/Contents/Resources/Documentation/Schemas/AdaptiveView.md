# ActionUI.AdaptiveView

JSON schema and usage documentation for `AdaptiveView`.

Drawn on every platform: Apple platforms, Linux, Windows, Android and the web.

On Android, turning the phone restarts the activity. A window shown with `ActionUI.Render` then starts anew, without what was typed in it, unless the activity handles the change itself (`android:configChanges`) or the app keeps an `ActionUI.LoadedWindow`.

```jsonc
// Sources/Views/AdaptiveView.swift
// JSON specification for ActionUI.AdaptiveView:
 {
   "type": "AdaptiveView",
   "id": 1,              // Optional: Non-zero positive integer; needed to read the value
   "layouts": [          // Required: The arrangements to choose from, in order. Note: Declared as a top-level key in JSON but stored in subviews["layouts"] by ActionUIElement.init(from:).
     {
       "name": "wide",   // Required: String, another one for each layout; the element's value while this layout is shown
       "when": [         // Optional: One condition, or an array of them of which one is enough. Without it the layout always matches, so it goes last
         { "minWidth": 480, "orientation": "landscape" },  // Everything in one condition must hold
         { "minWidth": 600 }
       ],
       "content": { "type": "HStack", "children": [] }     // Required: Single child view
     },
     {
       "name": "narrow",
       "content": { "type": "VStack", "children": [] }
     }
   ],
   "properties": {
     "valueChangeActionID": "layout.changed"  // Optional: Fired when another layout is shown, the first one included
   }
 }

 // Conditions: "minWidth", "maxWidth", "minHeight", "maxHeight" (points, the limit itself included) and
 // "orientation": "landscape" (wider than high) or "portrait" (all else, a square too).
 //
 // The first layout that matches is shown; when none does, the last one. The size compared is the space
 // the element is given, not the screen's or the window's, and any change of it counts: a window resized,
 // a phone turned, a sidebar shown. The on-screen keyboard does not count.
 //
 // AdaptiveView fills the space it is given, as GeometryReader does, so its size never depends on the
 // layout it shows. A layout smaller than that space is centered in it.
 //
 // The same id in two layouts is the same element, drawn in two ways: its value, rows and states are
 // shared, and a property set by the app applies in both. The properties its JSON gives come from the
 // layout shown, and so does its value until the app or the user changes it. Its type may differ (an
 // HStack here, a VStack there) unless both types have a value and of different kinds: a Text and a
 // Toggle cannot share an id. An id in one layout only exists all the time: its rows can be set while it is not shown.
 //
 // Another layout is a new view: scroll positions and keyboard focus are not kept. Only the layout shown
 // is built, so a picture or a LoadableView in another one loads nothing. An open sheet, cover or popover
 // stays open when the next layout has its element too; otherwise it closes, its dismiss action fires, and
 // it stays closed when its layout is shown again.
 //
 // Not for use in a "template", nor in a ScrollView along the direction it scrolls (there is no end to
 // the space there): put the ScrollView in the layouts.
 //
 // Observable state:
 //   value (String?)  The name of the layout shown; nil before the first one. Read-only.
 //
 // Note: Baseline View properties (padding, hidden, foregroundStyle, font, background, frame, opacity,
 // cornerRadius, actionID, disabled) and additional View protocol modifiers are inherited.
```
