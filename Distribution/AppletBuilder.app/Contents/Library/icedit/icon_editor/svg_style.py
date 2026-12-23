"""The part of CSS that SVG artwork uses: style attributes and <style> sheets, read into plain
property values. Selectors of names, classes, ids, lists, descendants and children are understood;
anything else is reported and left out."""

import re
import xml.etree.ElementTree as ET
from typing import Callable, Dict, List, Optional, Set, Tuple

MAX_RULES = 5000
# Rules tried against elements, at most. Each try takes about a microsecond, so a file with many
# rules and many elements that they could match would take minutes. This many take about 2 seconds.
MAX_TRIES = 3000000

_SIMPLE = re.compile(r"([a-zA-Z_][\w-]*|\*)?((?:[.#][^\s.#>+~:\[\]*,]+)*)")

# (combinator to the compound before, element name or None, ids, classes)
Compound = Tuple[str, Optional[str], List[str], List[str]]
Declarations = Dict[str, Tuple[str, bool]]


def _without_comments(text: str) -> str:
    parts = []
    position = 0
    while True:
        start = text.find("/*", position)
        if start < 0:
            return "".join(parts) + text[position:]
        parts.append(text[position:start])
        end = text.find("*/", start + 2)
        if end < 0:
            return "".join(parts)
        position = end + 2


def _split_declarations(text: str) -> List[str]:
    """text split at its semicolons, but not at those inside quotes or url(data:...)."""
    parts = []
    start = 0
    closing = ""
    for match in re.finditer(r"[;\"'()]", text):
        mark = match.group()
        if closing:
            closing = "" if mark == closing else closing
        elif mark == ";":
            parts.append(text[start:match.start()])
            start = match.end()
        elif mark != ")":
            closing = ")" if mark == "(" else mark
    return parts + [text[start:]]


def parse_declarations(text: str) -> Declarations:
    """"fill: red; stroke: none !important" as {name: (value, important)}."""
    found: Declarations = {}
    for part in _split_declarations(_without_comments(text)):
        name, colon, value = part.partition(":")
        name, value = name.strip(), value.strip()
        if not colon or not name or not value:
            continue
        important = value.lower().endswith("!important")
        if important:
            value = value[:-len("!important")].strip()
        if not name.startswith("--"):
            name = name.lower()
        if name == "marker":
            for end in ("start", "mid", "end"):
                found["marker-" + end] = (value, important)
        else:
            found[name] = (value, important)
    return found


def _parse_selector(text: str) -> Optional[List[Compound]]:
    compounds: List[Compound] = []
    combinator = " "
    for word in text.replace(">", " > ").split():
        if word == ">":
            if combinator == ">" or not compounds:
                return None
            combinator = ">"
            continue
        match = _SIMPLE.fullmatch(word)
        if not match:
            return None
        marks = re.findall(r"[.#][^.#]+", match.group(2))
        name = match.group(1)
        compounds.append((combinator, None if name in (None, "*") else name,
                          [m[1:] for m in marks if m[0] == "#"], [m[1:] for m in marks if m[0] == "."]))
        combinator = " "
    return compounds if compounds and combinator == " " else None


class StyleSheet:
    def __init__(self, text: str, warn: Callable[[str], None]):
        # (specificity, order, selector, declarations)
        self.rules: List[Tuple[Tuple[int, int, int], int, List[Compound], Declarations]] = []
        # The rules by what their last part asks of an element: ("#", id), (".", class), ("", name)
        # or ("*", ""), so that an element is tried only against rules that could match it
        self.by_key: Dict[Tuple[str, str], List[Tuple[Tuple[int, int, int], int, List[Compound], Declarations]]] = {}
        self.tries = 0
        self.warn = warn
        text = _without_comments(text).replace("<!--", "").replace("-->", "")
        position = 0
        while True:
            brace = text.find("{", position)
            if brace < 0:
                break
            prelude = text[position:brace]
            # Statements such as @import and @charset end at a semicolon and hold no rule. They are
            # links or have no effect here.
            prelude = prelude[prelude.rfind(";") + 1:].strip()
            end = self._block_end(text, brace)
            if prelude.startswith("@"):
                word = prelude.split()[0]
                if word != "@font-face":
                    warn("the style rule %s is not supported, and is ignored" % word[:40])
            else:
                self._add(prelude, parse_declarations(text[brace + 1:end]))
            position = end + 1
            if len(self.rules) > MAX_RULES:
                warn("it has more than %d style rules; the rest are ignored" % MAX_RULES)
                break

    @staticmethod
    def _block_end(text: str, brace: int) -> int:
        depth = 0
        for match in re.compile(r"[{}]").finditer(text, brace):
            depth += 1 if match.group() == "{" else -1
            if depth == 0:
                return match.start()
        return len(text)

    def _add(self, prelude: str, declarations: Declarations) -> None:
        for part in prelude.split(","):
            selector = _parse_selector(part)
            if selector is None:
                self.warn("the style selector %r is not supported, and is ignored" % part.strip()[:40])
                continue
            specificity = (sum(len(c[2]) for c in selector), sum(len(c[3]) for c in selector),
                           sum(1 for c in selector if c[1]))
            rule = (specificity, len(self.rules), selector, declarations)
            self.rules.append(rule)
            _, name, ids, classes = selector[-1]
            key = ("#", ids[0]) if ids else (".", classes[0]) if classes else ("", name) if name else ("*", "")
            self.by_key.setdefault(key, []).append(rule)

    def matching(self, element: ET.Element, parents: Dict[ET.Element, ET.Element]) -> List[Declarations]:
        """The declarations for element, the strongest last."""
        keys = [("*", ""), ("", element.tag.rsplit("}", 1)[-1])]
        if element.get("id"):
            keys.append(("#", element.get("id") or ""))
        keys.extend((".", c) for c in set((element.get("class") or "").split()))
        candidates = [rule for key in keys for rule in self.by_key.get(key, ())]
        self.tries += len(candidates)
        if self.tries > MAX_TRIES:
            raise ValueError("its style sheet is too costly to apply: more than %d tries of a rule" % MAX_TRIES)
        found = [rule for rule in candidates if _matches(rule[2], len(rule[2]) - 1, element, parents, set())]
        return [rule[3] for rule in sorted(found, key=lambda rule: rule[:2])]


def _matches(selector: List[Compound], index: int, element: ET.Element, parents: Dict[ET.Element, ET.Element],
             failed: Set[Tuple[int, ET.Element]]) -> bool:
    """failed holds what was tried in vain, so that a long selector is not tried again and again."""
    if (index, element) in failed:
        return False
    failed.add((index, element))
    combinator, name, ids, classes = selector[index]
    if name is not None and element.tag.rsplit("}", 1)[-1] != name:
        return False
    if any(element.get("id") != i for i in ids):
        return False
    own = (element.get("class") or "").split() if classes else []
    if any(c not in own for c in classes):
        return False
    if index == 0:
        return True
    ancestor = parents.get(element)
    while ancestor is not None:
        if _matches(selector, index - 1, ancestor, parents, failed):
            return True
        if combinator == ">":
            return False
        ancestor = parents.get(ancestor)
    return False
