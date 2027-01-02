# ActionUI.RichText

JSON schema and usage documentation for `RichText` (ActionUIRichText add-on).

```jsonc
// Add-ons/ActionUIRichText/Sources/RichText.swift
// JSON specification for ActionUI.RichText:
 {
   "type": "RichText",
   "id": 1,                  // Optional: Non-zero positive integer for runtime programmatic interaction
   "properties": {
     "markdown": "# Title\n\nA **bold** word, a `code` span, and a [link](https://example.com).",
                                             // Optional: Markdown source to render; seeds the element value.
                                             //           "" or nil renders an empty document.
     "baseFontSize": 15,                     // Optional: Number; base font point size. Omit for Dynamic Type body.
     "syntaxHighlighting": true,             // Optional: Bool; color fenced code blocks by language. Default from
                                             //           the RichText theme.
     "widthBehavior": "fill",                // Optional: "fill" (default) fills the proposed width, left-aligned -
                                             //           block / document layout. "hug" sizes to the content
                                             //           width, wrapping only when it exceeds the proposal (the
                                             //           messaging-bubble idiom; pair with frame.maxWidth to cap).
     "showFindBar": false,                   // Optional: Bool (default false); a find bar over this document
                                             //           (Cmd-F to open, Cmd-G / Shift-Cmd-G next / previous, Escape
                                             //           to close, options for case / whole word / diacritics).
                                             //           Matches are painted behind the text without re-laying it
                                             //           out. Off, states["search"] still highlights (see below).
     "remoteImages": "on-click",             // Optional (default "on-click", or what the host's configuration sets
                                             //           as trust.remoteImages): when http / https images are fetched.
                                             //           "automatic": as soon as the document renders. "on-click": a
                                             //           placeholder shows the alt text and the image's host until
                                             //           the reader clicks it. "never": not fetched. data: images
                                             //           always show. Use "on-click" or "never" for Markdown a model
                                             //           or an agent wrote: an image URL can carry data out.
                                             //           With "on-click", an image from a server the host named in its
                                             //           configuration (trust.remoteImageOrigins) loads at once.
                                             //           On the web the page's own server needs no entry there.
     "baseURL": "/path/to/README.md"         // Optional: where the Markdown lives, so relative image paths
                                             //           (logo.png, img/a.png, ../logo.png) are found: the
                                             //           path of the Markdown file or of its folder (a relative one starts
                                             //           from the folder of the JSON file), or a file:,
                                             //           http: or https: address (a folder's ends in "/").
                                             //           Without it a relative image path cannot load.
   }
 }
// Local file: images show as the host's trust policy allows a local file read, as for an Image's filePath; a
// refused one shows its alt text as an image that cannot load.
// A rich-text DISPLAY element backed by the RichText package, implemented as an ActionUI add-on
// (registered via ActionUIRichText.register()):
//   macOS / iOS / visionOS - RichText.RichText (a SwiftUI View; RichText's platforms).
//   Linux - RichTextGtkView (a GtkTextView). Ctrl+F, Ctrl+G and Shift+Ctrl+G stand for the Cmd keys, while the focus
//   is inside the element; copy gives HTML and Markdown, not RTF; only a table's last column wraps.
// A whole Markdown document (headings, code blocks, quotes, lists, GFM tables, inline styling, links) is
// laid out into ONE native text view, so the entire document is selectable and copyable as a single unit
// (copy is table-aware: RTF / HTML / Markdown).
//
// Observable state (via getElementValue / setElementValue):
//   value (String)   Current Markdown source. Write new Markdown to re-render; "" or nil renders empty.
//
// Runtime state (via setElementState):
//   states["search"] (String)   A query: a non-empty value highlights every match and presents the find
//                               bar with the term when "showFindBar" is on (without taking the keyboard focus);
//                               "" clears. The element seeds the key as a String, so any text is accepted
//                               (core fixes a state key's type on its first write). The channel re-delivers
//                               its value on every states change, so a value equal to the last applied one
//                               is ignored - the reader can close the bar without it springing back; to
//                               re-open with the same term, set "" and then the term again.
//                               Each new current match is scrolled into view in the scroller around the
//                               element (a ScrollView), as on the web, Android, Linux and Windows.
//                               The find keys act only while the focus is in the document or its bar, so
//                               two elements with "showFindBar" in one window do not contend for Cmd-F.
//                               Cmd-G / Shift-Cmd-G / Escape exist only while the bar is shown.
//
// Note: baseline View properties (padding, hidden, background, frame, opacity, cornerRadius, actionID,
// onAppearActionID, onDisappearActionID, etc.) are inherited from base View. The document is read-only but
// selectable, self-sizes to its content for the proposed width, and handles its own links (http/https/mailto/tel).
```
