# ActionUI.SecureField

JSON schema and usage documentation for `SecureField`.

```jsonc
// Sources/Views/SecureField.swift
// JSON specification for ActionUI.SecureField:
 {
   "type": "SecureField",
   "id": 1,              // Optional: Non-zero positive integer for runtime programmatic interaction
   "properties": {
     "title": "Password",             // Optional: String label for the field, defaults to "" (shown in Form/LabeledContent contexts)
     "text": "",                       // Optional: String initial value, defaults to ""
     "prompt": "Enter password",       // Optional: String prompt (placeholder) shown inside the field when empty, defaults to nil
     "textContentType": "password",    // Optional: String for content type, must be one of: "password", "newPassword", "oneTimeCode"; defaults to nil, ignored on macOS
     "actionID": "secure.submit"       // Optional: String for action triggered on submit (e.g., Return key)
                                       //   On macOS and Linux, actionID is also triggered when the field loses focus (tab away, click elsewhere),
                                       //   matching classic AppKit text field behavior where ending editing commits the value.
   }
   // Note: The SecureField view triggers an action via 'actionID' when the user submits input (e.g., Return key or "Done" on iOS). Without an actionID, Return on macOS, Linux and Windows goes to the window's default button (a Button with "keyboardShortcut": {"key": "return", "modifiers": []}), as in a TextField. A password set twice: give the confirmation field a valueChangeActionID, compare the two values in its handler, and enable the default button only when they match. Supported values for "textContentType": "password", "newPassword", "oneTimeCode" (ignored on macOS). Baseline View properties (padding, hidden, foregroundStyle, font, background, frame, opacity, cornerRadius, disabled) and additional View protocol modifiers are inherited and applied via ActionUIRegistry.shared.applyModifiers(to: baseView, properties: element.properties). On macOS, the default text field style (likely rounded) is used.
 }
// Observable state:
//   value (String)   Current text entered in the secure field (via getElementValue / setElementValue).
```
