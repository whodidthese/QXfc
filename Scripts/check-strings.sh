#!/usr/bin/env python3
"""檢查字串目錄的翻譯是否完整。

用法：Scripts/check-strings.sh [語言…]      預設檢查 en zh-Hant

有下列情況就算沒通過，並列出是哪一條：
- 指定的語言沒有翻譯、翻譯是空的，或標記為尚未完成
- 翻譯裡的格式代號（%@、%lld 等）和原文的數量或型別不同
- 沒有給譯者看的說明
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOGS = [ROOT / "QXfc/Support/Localizable.xcstrings", ROOT / "QXfc/Support/InfoPlist.xcstrings"]
SPECIFIER = re.compile(r"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(hh|h|ll|l|q|z|t|j|L)?([@dDuUxXoOfFeEgGcCsSpaAi%])")


def arguments(text):
    """格式代號對應的參數：{第幾個: 型別}。沒寫位置（%1$@ 的 1$）的依出現順序編號。"""
    found, order = {}, 0
    for position, length, kind in SPECIFIER.findall(text):
        if kind == "%":
            continue
        if position:
            index = int(position)
        else:
            order += 1
            index = order
        found.setdefault(index, set()).add(length + kind)
    return found


def units(node, path=""):
    """列出一個語言底下所有的文字，包括依數量或裝置變化的各種寫法。"""
    if "stringUnit" in node:
        yield path, node["stringUnit"]
    for kind, cases in node.get("variations", {}).items():
        for case, child in cases.items():
            yield from units(child, f"{path}[{kind}.{case}]")


def check(catalog, languages):
    data = json.loads(catalog.read_text(encoding="utf-8"))
    problems = []
    for key, entry in data["strings"].items():
        if entry.get("shouldTranslate") is False:
            continue
        if not entry.get("comment", "").strip():
            problems.append((key, "沒有給譯者的說明"))
        for language in languages:
            found = list(units(entry.get("localizations", {}).get(language, {})))
            if not found:
                problems.append((key, f"{language}：沒有翻譯"))
            for path, unit in found:
                value = unit.get("value", "")
                if not value.strip():
                    problems.append((key, f"{language}{path}：翻譯是空的"))
                    continue
                if unit.get("state") != "translated":
                    problems.append((key, f"{language}{path}：狀態是 {unit.get('state')}"))
                if arguments(value) != arguments(key):
                    problems.append((key, f"{language}{path}：格式代號和原文不同：{value!r}"))
    return len(data["strings"]), problems


def main():
    languages = sys.argv[1:] or ["en", "zh-Hant"]
    failed = False
    for catalog in CATALOGS:
        count, problems = check(catalog, languages)
        for key, reason in problems:
            print(f"FAIL  {catalog.name}  {key!r}  {reason}")
        print(f"{catalog.name}：{count} 條，{len(problems)} 個問題（{' '.join(languages)}）")
        failed = failed or bool(problems)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
