# ActionUI.WebView

JSON schema and usage documentation for `WebView`.

```jsonc
// Sources/Views/WebView.swift
// JSON specification for ActionUI.WebView:
 {
   "type": "WebView",
   "id": 1,              // Required: Non-zero positive integer for runtime programmatic interaction
   "properties": {
     "url": "https://www.swift.org",        // Optional: Initial URL to load; takes precedence over html
     "html": "<h1>Hello</h1>",             // Optional: Inline HTML to render (used when url is absent)
     "baseURL": "https://example.com",      // Optional: Base URL for resolving relative links in html content
     "customUserAgent": "MyApp/1.0",        // Optional: Overrides the default WebKit user agent string
     "backForwardNavigationGestures": true, // Optional: Bool, enable swipe back/forward gestures; default true
     "magnificationGestures": true,         // Optional: Bool, enable pinch-to-zoom; default true
     "linkPreviews": true,                  // Optional: Bool, enable long-press link previews; default true
     "limitsNavigationsToAppBoundDomains": false, // Optional: Bool; restrict navigation to app-bound domains; default false
     "upgradeKnownHostsToHTTPS": false,           // Optional: Bool; auto-upgrade known HTTP hosts to HTTPS; default false
     "userScripts": [   // Optional: JS injected on every page load via WKUserScript
       {
         "injectionTime": "documentStart", // Required: "documentStart" or "documentEnd"
         "source": "window.myFlag = true;", // One of source / filePath / resourceName is required:
         // "filePath": "/path/to/script.js",   path to .js file on disk (a relative one starts from the folder of the JSON file)
         // "resourceName": "MyScript.js",               .js resource in the app's main bundle (.js extension optional; a name with "/" is not found)
         "forMainFrameOnly": false          // Optional Bool; false = inject into all frames; default false
       }
     ],
     "valueChangeActionID": "onURLChange",  // Optional: Fired when the page URL changes after navigation completes
     "navigationActionID": "onNavigation"   // Optional: Fired when isLoading changes (navigation started / finished)
   }
   // Note: Two backings exist and are selected globally by the host app via
   //   ActionUIRegistry.shared.webViewImplementation:
   //     .native  (default) – a UIKit/AppKit WKWebView wrapped in NS/UIViewRepresentable.
   //                          Works on the package baseline (macOS 14.6+ / iOS 17.6+).
   //     .swiftUI            – SwiftUI's WebKit.WebView. Requires iOS 26.0+ / macOS 26.0+;
   //                          on older OS versions it falls back to the native backing.
   //   Both backings expose the identical observable surface and honour the same properties.
   // Note: userScripts are injected via WKUserScript on each page load, so they persist across reloads
   //   but cannot be changed after the view is first rendered.
   //   Use "source" for inline JS, "filePath" for the path of a .js file on disk, or
   //   "resourceName" to load a .js file from the app's main bundle (strip .js extension or include it).
   // Note: a WebView saves a file only where the host says. With no download handler set
   //   (ActionUIModel.shared.webViewDownloadHandler; actionUISetWebViewDownloadHandler in C) nothing a page
   //   offers is saved. With one, each file is put to it and it answers with a path or cancels.
   //   The native backing only: the .swiftUI backing saves no files.
   //   Android: the WebView fetches no file. The handler (ActionUIModel.webViewDownloadHandler) is only told of
   //   each one, with the user agent too, and the host fetches it or does nothing; it gives no path.
   // Baseline View properties (padding, hidden, foregroundStyle, font, background, frame, opacity,
   // cornerRadius, actionID, disabled, onAppearActionID, onDisappearActionID, etc.) are inherited.
 }
// Observable state:
//   value (String)                      Current page URL (via getElementValue / setElementValue).
//                                       Write a URL string to navigate, or one of these commands:
//                                         "#goBack"    – navigate back  (no-op if canGoBack is false)
//                                         "#goForward" – navigate forward (no-op if canGoForward is false)
//                                         "#reload"    – reload the current page
//                                         "#stop"      – cancel an in-flight load
//   states["title"]            String?  Page <title> text; absent until first load completes.
//   states["isLoading"]        Bool     true while a navigation is in flight.
//   states["estimatedProgress"] Double  0.0–1.0 load progress.
//   states["canGoBack"]        Bool     Back list has entries.
//   states["canGoForward"]     Bool     Forward list has entries.
// All states accessible via getElementState / setElementState.
```
