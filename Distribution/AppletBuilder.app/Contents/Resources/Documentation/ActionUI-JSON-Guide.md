# ActionUI JSON Guide

ActionUI renders native views from JSON descriptions across **five platforms from one document**: SwiftUI on Apple, GTK 4 and libadwaita on Linux, WinUI 3 on Windows, Jetpack Compose on Android, and DOM/CSS in the browser. The JSON vocabulary is SwiftUI's — the same rules for stacking, alignment, spacing, and modifiers — and the Linux, Windows, Android and Web renderers reproduce that same schema. If you know SwiftUI, you know ActionUI JSON, on every platform.

Everything in this guide is **cross-platform unless a row or note marks it otherwise**. The [Cross-Platform and Platform-Specific Behavior](#cross-platform-and-platform-specific-behavior) section explains how the same document behaves across the five renderers and what to expect where they differ.

## Platforms

| Platform | Minimum | Native layer |
|----------|---------|--------------|
| macOS | 14.6+ | SwiftUI |
| iOS / iPadOS | 17.6+ | SwiftUI |
| watchOS | 10.6+ | SwiftUI |
| tvOS | 17.6+ | SwiftUI |
| visionOS | 2.6+ | SwiftUI |
| Android | 12.0+ | Jetpack Compose |
| Web | Any modern browser | DOM / CSS (no build step) |
| Linux | GNOME 48+ (GTK 4.18, libadwaita 1.7), e.g. Debian 13, Ubuntu 26.04 | GTK 4 / libadwaita (in Swift) |

Some elements look or behave a little differently on Linux; [ActionUI on Linux](https://github.com/abra-code/ActionUI/blob/main/ActionUIAdwaita/README.md#what-is-there-and-what-is-not-yet) lists the differences.

## JSON Structure

Every element has a `type`, an optional integer `id`, and a `properties` object. Container elements have a `children` array.

```json
{
  "type": "ElementType",
  "id": 1,
  "properties": {
    "key": "value"
  },
  "children": []
}
```

- **`type`** — the element name, using SwiftUI's vocabulary as the shared cross-platform name: `"VStack"`, `"Button"`, `"TextField"`, etc.
- **`id`** — positive integer for programmatic access (get/set values, enable/disable). Views without an `id` are static.
- **`properties`** — element-specific and universal modifier properties.
- **`children`** — ordered list of child elements (for containers only).

## Window Content

A window content JSON defines the root view. The root is typically a layout container:

```json
{
  "type": "VStack",
  "properties": {
    "spacing": 12,
    "alignment": "leading",
    "padding": "default",
    "frame": {
      "minWidth": 400,
      "minHeight": 300,
      "idealWidth": 600,
      "idealHeight": 400
    }
  },
  "children": [
    {
      "type": "Text",
      "properties": {
        "text": "Hello, ActionUI!",
        "font": "title"
      }
    },
    {
      "type": "Button",
      "id": 1,
      "properties": {
        "title": "Click Me",
        "buttonStyle": "borderedProminent",
        "actionID": "button.clicked"
      }
    }
  ]
}
```

## Cross-Platform and Platform-Specific Behavior

One JSON document is meant to render on all five renderers. In practice that breaks down into three categories:

**Cross-platform (the default).** The structure, element types, properties, universal modifiers, actions, and runtime get/set behavior described in this guide work the same on Apple, Linux, Windows, Android, and Web. You author once and the same document drives all five. The great majority of elements and modifiers fall here.

**Same intent, native appearance.** An element that is cross-platform still adopts each platform's look and conventions rather than emulating one everywhere. A `Toggle` is an AppKit/UIKit switch on Apple, a Material switch on Android, and a styled checkbox/switch on Web; a window-level toast is a styled overlay on Apple and a Material snackbar on Android; semantic system colors resolve to each platform's adaptive theme. The JSON does not change — the rendering honors the host.

**Platform-specific (marked explicitly).** A few elements or property values only exist where the underlying framework provides them. These are called out with a platform marker in the tables below (for example **macOS** on `HSplitView`). On a platform that lacks a given element, ActionUI **degrades gracefully**: the element is skipped and a validation warning is emitted rather than crashing, so a document that leans on a macOS-only element still loads elsewhere with that piece absent.

**Marker legend used below:** an unmarked row is cross-platform. **macOS** / **iOS** / **Apple** / **Linux** / **Windows** / **Android** / **Web** in a Description cell means the element or behavior is limited to, or only meaningful on, those platforms.

### Per-Platform Property Overrides

When you want the *same* element to carry a different value on one platform, suffix the property key with `:<platform>`. At load time each renderer keeps the variant matching the platform it runs on and drops the rest, so one document holds per-platform values with no host code. This is resolved uniformly on Apple, Linux, Windows, Android, and Web.

```json
{
  "type": "Text",
  "properties": {
    "text": "Settings",
    "font": "title",
    "font:android": "headline",
    "padding:macos": "default"
  }
}
```

Here `font` is `"headline"` on Android and `"title"` everywhere else, and the `padding` applies on macOS only.

Resolution rules:

- **Recognized tokens:** `ios`, `macos`, `tvos`, `watchos`, `visionos`, `apple` (matches any Apple platform), `android`, `web`, `linux`, and `windows`. (`androidtv`, `wear`, and `desktop` are reserved for future use and match nothing today.)
- **Specificity:** a specific token beats `apple`, which beats the unsuffixed key. So with `title`, `title:apple`, and `title:macos` all present, macOS uses `title:macos`, other Apple platforms use `title:apple`, and non-Apple platforms use `title`.
- **Fallback:** the unsuffixed key is used when no suffixed variant matches the current platform.
- **Inactive platform:** a key aimed at a recognized but non-active platform (e.g. `font:ios` seen on Android) is dropped silently.
- **Typos:** an unrecognized suffix (e.g. `font:Android` with a capital A) is dropped **and logs a warning**, so mistakes surface instead of passing through.

The suffix works on any key at any depth — top-level properties, nested objects, even Canvas operation entries — and the key is split on its **last** colon, so base names may themselves contain colons.

#### Elements present on some platforms only

The suffix also works on an element's `type`. An element whose `type` is given **only** for some platforms, with no unsuffixed `type`, is left out everywhere else: it is not built and takes no space, and its `id` is free there.

```json
{
  "type": "VStack",
  "children": [
    { "type": "Text", "properties": { "text": "Build" } },
    { "type:apple": "Toggle", "id": 12, "properties": { "title": "Show in the menu bar" } }
  ]
}
```

On Apple platforms the `Toggle` follows the `Text`; on Android, Web and Linux the stack holds the `Text` alone. Unlike `hidden`, which keeps the element's space, nothing is left behind. The root element must have a `type` on every platform the document is loaded on: a document whose root has none does not load there (Android shows an empty window). The verifier deployed to one platform (`--platform <p>`) skips such an element there without a message, as it drops other platforms' properties.

## Layout Containers

Layout follows SwiftUI stacking rules:

| Container | Description |
|-----------|-------------|
| `HStack` | Horizontal layout |
| `VStack` | Vertical layout |
| `ZStack` | Overlay (back to front) |
| `Form` | Settings-style grouped layout (inset-grouped on mobile) |
| `Grid` | Two-dimensional grid |
| `ScrollView` | Scrollable content |
| `TabView` | Tabbed interface (collapses to a bottom tab bar on phones) |
| `HSplitView` | Horizontal split — **macOS** |
| `VSplitView` | Vertical split — **macOS** |
| `NavigationSplitView` | Sidebar + detail |
| `AdaptiveView` | One of several layouts, chosen by the space it is given: a resized window, a turned phone (Apple platforms so far) |
| `Group` | Logical grouping without visual effect |
| `GroupBox` | Bordered group with optional title |
| `Section` | Labeled section within Form or List |

### Templates

A container can show one row per item of data instead of fixed children: give it a `"template"` element in place of `"children"`, and an `id`. The program sets the rows at run time (`setElementRows`), and the container shows the template once per row, with `$1`, `$2`, ... in its string properties replaced by the row's columns (`$0` is all columns). HStack, VStack, ZStack, Group, LazyVStack, LazyHStack, LazyVGrid, LazyHGrid, List, Section and DisclosureGroup accept a template; their schemas give the details.

Build the template itself from HStack, VStack, ZStack and Group, with controls and display elements inside them. Other containers inside a template, and a container with its own `"template"` inside another template, are not supported.

## Input Controls

| Element | Description | Value type |
|---------|-------------|------------|
| `TextField` | Single-line text input | String |
| `SecureField` | Password input | String |
| `TextEditor` | Multi-line text editor | String |
| `Picker` | Dropdown or segmented selection | String (tag) |
| `DatePicker` | Date/time selection | Date string |
| `ColorPicker` | Color selection | Color string |
| `Toggle` | On/off switch | Bool |
| `Slider` | Numeric range | Double |
| `Button` | Clickable action trigger | — |

## Display Elements

| Element | Description |
|---------|-------------|
| `Text` | Static or dynamic text |
| `Label` | Text + icon |
| `Image` | System symbol, asset, or file image |
| `AsyncImage` | Image loaded from URL |
| `ProgressView` | Determinate or indeterminate progress |
| `Gauge` | Value indicator |
| `Chart` | Bar, line, point, area, rule, rectangle and sector charts (Swift Charts on Apple, ActionUI's own drawing on Linux, Windows, Android and the web) - **Apple**, **Linux**, **Windows**, **Android**, **Web**; see [Charts](#charts) |
| `Table` | Multi-column data table - **macOS, iOS, visionOS, Linux, Windows, Android, Web** (an iPhone and Android show only the first column, as a list; Web can show stacked cards on narrow screens) |
| `List` | Scrollable list of items |
| `Divider` | Visual separator |
| `Spacer` | Flexible space |

## Charts

`Chart` draws a chart with Swift Charts. The whole chart is one property, `chart`: a description holding the columns of the data, optional inline rows, and the marks in Swift Charts' vocabulary (`BarMark`, `LineMark`, `PointMark`, `AreaMark`, `RuleMark`, `RectangleMark`, `SectorMark`), grouped by `ForEach` and `Plot`.

```json
{
  "type": "Chart",
  "id": 10,
  "properties": {
    "frame": { "minHeight": 240 },
    "chart": {
      "columns": ["day", { "name": "visits", "type": "number" }],
      "data": [["Mon", 120], ["Tue", 180], ["Wed", 150]],
      "content": [
        { "type": "ForEach", "content": [
          { "type": "BarMark",
            "x": { "label": "Day", "value": "$day" },
            "y": { "label": "Visits", "value": "$visits" } }
        ] }
      ],
      "chartYAxisLabel": "Visits"
    }
  }
}
```

- **Columns** name and type the cells of each row: `string` (a bare name is a string column), `number`, `integer` or `date`. Dates are ISO 8601; `"2026-08-03"` is a calendar day.
- **ForEach** draws its content once per row. Inside it, `"$name"` (or `"$1"`, counting from 1) reads that cell of the row. Outside a ForEach, a `"$..."` string is plain text.
- **Values** are objects, `{"label", "value"}`, with an optional `"type"` and, for dates, a `"unit"` (`day`, `weekOfYear`, `month`, ...). Each mark takes the keys of one Swift Charts initializer, for example `x` and `y`, or `x`, `yStart` and `yEnd`.
- **Mark modifiers** sit on the mark: `foregroundStyle`, `symbol`, `lineStyle`, `interpolationMethod`, `cornerRadius` and more. `{"by": value}` styles the marks by a column and adds a legend. A `Plot` applies its modifiers to every mark inside it.
- **Chart keys** set the scales (`chartXScale`, `chartYScale`, and style scales such as `chartForegroundStyleScale`), the axes (`chartXAxis`: `"hidden"`, or up to 4 `AxisMarks` with their values, grid lines, ticks and label formats), the axis titles (`chartXAxisLabel`), the legend (`chartLegend`) and the plot area (`chartPlotStyle`).

**At runtime** (give the Chart an `id`):

- Replace the chart whole by setting its `chart` property to a new description. A description with `data` also replaces the rows; one without keeps them.
- Stream data with the rows calls (set, append and clear rows), as for a Table: each row is an array of cells in column order. The in-process adapters take cells as strings (`"120"`, `"2026-08-03"`). Changing the rows never changes the description.

**Selection.** `"chartXSelection": "value"` (or `"range"`; also `chartYSelection`, and `"chartAngleSelection": "value"` for sectors) lets the user select with the pointer or by touch, as Swift Charts does on each platform. The selection becomes the chart's value, a JSON string such as `{"x": "Tue"}` (`""` when nothing is selected), and `valueChangeActionID` fires once the selection settles; `"selectionActionTiming": "continuous"` fires it on every change. Swift Charts draws nothing for a selection, so draw it with a mark outside the ForEach whose value is `"$selection"`, drawn only while something is selected:

```json
{ "type": "RuleMark", "x": { "label": "Selected", "value": "$selection" }, "foregroundStyle": "gray.opacity(0.4)" }
```

**Scrolling.** `"chartScrollableAxes": "horizontal"` makes the chart scroll; `"chartXVisibleDomain": {"length": 30}` sets how much of the axis shows (data units on a number axis, seconds on a date axis, a count of categories on a string axis), and `"chartScrollPosition": {"initialX": "2026-09-01"}` where it starts.

**Annotations.** `"annotation"` on a mark draws an ActionUI view next to it, as Swift Charts' `annotation` modifier does; `alignment`, `spacing` and `overflowResolution` follow Swift too. The view is built for each row, as a template row is, so inside a ForEach its text reads the row's cells:

```json
{ "type": "BarMark", "x": { "label": "Day", "value": "$day" }, "y": { "label": "Visits", "value": "$visits" },
  "annotation": { "position": "top", "content": { "type": "Text", "properties": { "text": "$visits", "font": "caption" } } } }
```

Annotate a few marks (a goal line, the selection, the largest values), not every row of a long series: past 1000 annotations Swift Charts takes seconds to draw, and the chart leaves them out with a warning.

**Checks.** The verifier checks the description's structure: mark types, the keys of each initializer, value types and enum values. ActionUI warns about the rest when it draws the chart: a `"$name"` that names no column, a row whose cell does not parse under its column's type (the row is skipped). Settings Swift Charts cannot draw, such as a log scale that reaches 0 or a stride that would draw thousands of axis marks, are refused or fall back to the automatic form, with a warning.

**Platforms.** Apple (Swift Charts), Linux, Windows, Android and the web (ActionUI's own drawing, comparable to Swift Charts rather than identical; the differences are listed in [Schemas/Chart.md](Schemas/Chart.md)).

The complete vocabulary is in [Schemas/Chart.md](Schemas/Chart.md); a template is in [Elements/Chart.json](Elements/Chart.json).

## Universal Modifiers

All elements support these properties (inherited from the base View):

**Layout:** `padding`, `frame`, `background`, `cornerRadius`, `position`, `offset`
**Styling:** `foregroundStyle`, `font`, `opacity`, `shadow`, `border`
**Sizing:** `controlSize` (`"mini"`, `"small"`, `"regular"`, `"large"`, `"extraLarge"`)
**Behavior:** `hidden`, `collapsed`, `disabled`, `actionID`, `keyboardShortcut`
**Accessibility:** `accessibilityLabel`, `accessibilityHint`, `accessibilityHidden`, `accessibilityIdentifier`, `help` (a tooltip; on a disabled control, say why it is disabled)

## Actions

Views with an `actionID` property fire action callbacks on user interaction. The host application receives the action ID string and can respond accordingly.

```json
{
  "type": "Button",
  "id": 10,
  "properties": {
    "title": "Save",
    "actionID": "document.save",
    "keyboardShortcut": {
      "key": "s",
      "modifiers": ["command"]
    }
  }
}
```

## View IDs and Programmatic Access

Views with an integer `id` can be read and modified at runtime:

- **Get/set value** — read text from a TextField, set text on a Label
- **Enable/disable** — toggle interactivity
- **Show/hide** — control visibility
- **Get/set properties** — modify any property dynamically

## Element Reference

See [ActionUI-Elements.md](ActionUI-Elements.md) for the full list of all elements with:
- **Schema** (.md) — complete JSON specification with all properties documented
- **Template** (.json) — clean, copy-paste-ready JSON for each element

## Menu Bar

A **view** document has an object root (above). A **menu-bar** document
(`MainMenu.json`) has an **array** root and customizes the application menu bar —
adding menus, inserting/replacing items in the standard menus, or removing them.
See [ActionUI-MenuBar-JSON-Guide.md](ActionUI-MenuBar-JSON-Guide.md).

The application menu bar is a **macOS** concept. The same document is reinterpreted as each window's primary menu on Linux, a menu bar across the top of each window on Windows, and a top app bar on Android and Web; watchOS/tvOS have no menu bar and ignore it.

## Examples

Working examples of every element type are available at:
https://github.com/abra-code/ActionUI/tree/main/ActionUISwiftTestApp/Resources/

## License

ActionUI is licensed under the [PolyForm Small Business License 1.0.0](https://polyformproject.org/licenses/small-business/1.0.0). It is free for individuals' personal projects, and for any use by or for an organization with fewer than 100 people and under about $1.3M in revenue in the prior year (with the organizations that control it or that it controls). Any other organization needs a license for any use, including internal tools and open-source projects it runs; see the README.
