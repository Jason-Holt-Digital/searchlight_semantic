"""Writes the tokenizer parity fixtures from Hugging Face `tokenizers`.

    uv run --no-project --python 3.12 --with tokenizers==0.22.1 \
      python tool/parity/generate.py fixtures TOKENIZER_JSON CORPUS_DIR \
      QUESTIONS_JSON OUT.json.gz

    uv run --no-project --python 3.12 --with tokenizers==0.22.1 \
      python tool/parity/generate.py pages TOKENIZER_JSON PAGES_JSONL OUT.jsonl

`fixtures` builds `test/parity/fixtures.json.gz`: every page and paragraph
of the public corpus (searchlight's `tool/searchbench/corpus`), the
Universal Declaration of Human Rights in the languages below (downloaded
from the UDHR in XML project at a pinned commit), the SEM-0 questions, edge
cases, and one long text. Each text is encoded with the `query: ` and
`passage: ` prefixes, truncated to 512 ids as the model is used.

`pages` encodes `passage: ` + each line's `text` of a pages JSONL file for
the engine-live check. Its output holds page text: keep it out of the
repository.
"""

import gzip
import hashlib
import json
import os
import sys
import urllib.request
import xml.etree.ElementTree as ET

import tokenizers
from tokenizers import Tokenizer

TOKENIZERS_VERSION = "0.22.1"
UDHR_COMMIT = "e6a1b6f8cb048fba115d6b81bab47875a4eca0d8"
UDHR_URL = (
    "https://raw.githubusercontent.com/eric-muller/udhr/"
    f"{UDHR_COMMIT}/data/udhr/udhr_{{}}.xml"
)
UDHR_LANGUAGES = [
    # Latin
    "eng",
    "fra",
    "deu_1996",
    "spa",
    "por_BR",
    "ita",
    "nld",
    "pol",
    "ces",
    "tur",
    "vie",
    "ind",
    "swe",
    "hun",
    "yor",
    "hau_NG",
    # Cyrillic
    "rus",
    "ukr",
    "bul",
    "srp_cyrl",
    "kaz",
    # Greek
    "ell_monotonic",
    "ell_polytonic",
    # Arabic, Hebrew, Thaana
    "arb",
    "pes_1",
    "urd",
    "heb",
    "ydd",
    "div",
    # Indic
    "hin",
    "mar",
    "nep",
    "ben",
    "tam",
    "tel",
    "sin",
    # Southeast Asian
    "tha",
    "lao",
    "khm",
    "mya",
    # Chinese, Japanese, Korean
    "cmn_hans",
    "cmn_hant",
    "yue",
    "jpn",
    "kor",
    # Other scripts
    "kat",
    "hye",
    "amh",
    "bod",
    "chr_cased",
    "iii",
    "zgh",
    "fuf_adlm",
    "vai",
]
LONG_TEXT_TOKENS = 7264

EDGE_CASES = [
    "",
    " ",
    "   ",
    "\t",
    "\n\n\n",
    " \t\r\n ",
    "a  b   c    d",
    "trailing space ",
    " leading space",
    "<s>",
    "<s> </s>",
    "a<s>b",
    "<s><s></s>",
    "</s>hello<pad>",
    "<unk> and <mask>",
    "<s",
    "s>",
    "< s >",
    "<S>",
    "<<s>>",
    "\u2581",
    "\u2581\u2581word",
    "word\u2581",
    "emoji 👍 👍🏽 👨‍👩‍👧‍👦 🇺🇸 🏳️‍🌈 ❤️ ☺︎ 🧑🏿‍🚀",
    "😀😃😄😁",
    "e\u0301 a\u0308\u0304 o\u0328\u0301 n\u0303",
    "Tie\u0302\u0301ng Vie\u0323\u0302t",
    "\u0915\u094d\u0937 \u0915\u093c \u0928\u094d\u200d",
    "\u1100\u1161\u11a8 \u1112\u1161\u11ab",
    "zero\u200bwidth \u200cjoiner\u200d \ufeffbom \u2060word",
    "\u200b",
    "\u200b\u200d",
    "\u00ad",
    "soft\u00adhyphen",
    "ﬁ ﬂ ﬀ ﬃ ﬄ ﬅ ﬆ Ꜳ ǆ Ǳ",
    "office ﬁnance ﬂow",
    "1234567890" * 20,
    "3.14159265358979323846264338327950288419716939937510",
    "1,234,567,890.00 -0.000001 1e-308 0x7FFFFFFF",
    "Ｆｕｌｌｗｉｄｔｈ ＡＢＣ １２３ ｶﾀｶﾅ",
    "… ‥ ⅓ ½ ² ³ ⁴ ₁ ℃ № ™ ㎏ ① Ⅻ ⅻ",
    "\u00a0nbsp\u00a0\u00a0space\u2003em\u3000ideographic",
    "quotes “double” ‘single’ «guillemets» „low“",
    "dash – — ― ‐ ‑ minus −",
    "nul\u0000char",
    "bell\u0007 tab\t vt\u000b ff\u000c",
    "\r\n line \r\n",
    "\u202eright to left override\u202c",
    "mixed עברית English العربية 中文 日本語 한국어",
    "ǅungla ǈubav ǋego",
    "İstanbul ıi ß ẞ",
    "ゔ が ｶﾞ",
    "\U0001d400\U0001d401 \U0001d7d8",
    "x" * 2000,
    "supercalifragilisticexpialidocious" * 10,
    "\U0010ffff \ue000 private use",
    "\ufffd replacement",
]


def encode(tok, text):
    return tok.encode(text).ids


def corpus_texts(corpus_dir):
    texts = []
    for book in ("srd-5.1", "fate-core-srd"):
        with open(f"{corpus_dir}/{book}.txt", encoding="utf-8") as f:
            pages = f.read().split("\f")
        for number, page in enumerate(pages, start=1):
            if not page.strip():
                continue
            texts.append((f"{book} page {number}", page))
            for index, paragraph in enumerate(page.split("\n\n")):
                if paragraph.strip() and paragraph != page:
                    texts.append((f"{book} page {number} paragraph {index}", paragraph))
    return texts


def udhr_texts():
    texts = []
    for language in UDHR_LANGUAGES:
        with urllib.request.urlopen(UDHR_URL.format(language)) as response:
            root = ET.fromstring(response.read())
        index = 0
        for element in root.iter():
            if element.tag.split("}")[-1] not in ("title", "para"):
                continue
            text = "".join(element.itertext()).strip()
            if text:
                texts.append((f"udhr {language} {index}", text))
                index += 1
    return texts


def question_texts(questions_path):
    with open(questions_path, encoding="utf-8") as f:
        questions = json.load(f)
    texts = []
    for question in questions:
        for field, value in question.items():
            if isinstance(value, str):
                texts.append((f"question {question['id']} {field}", value))
    return texts


def long_text(tok, corpus_dir):
    with open(f"{corpus_dir}/srd-5.1.txt", encoding="utf-8") as f:
        pages = f.read().split("\f")
    tok.no_truncation()
    words = " ".join(pages[100:140]).split(" ")
    low, high = 1, len(words)
    while low < high:
        middle = (low + high) // 2
        if len(tok.encode(" ".join(words[:middle])).ids) < LONG_TEXT_TOKENS:
            low = middle + 1
        else:
            high = middle
    text = " ".join(words[:low])
    count = len(tok.encode(text).ids)
    tok.enable_truncation(512)
    return (f"srd-5.1 pages 101 to 140, cut to {count} tokens", text)


def fixtures(tokenizer_path, corpus_dir, questions_path, out):
    tok = Tokenizer.from_file(tokenizer_path)
    texts = [(f"edge {i}", t) for i, t in enumerate(EDGE_CASES)]
    texts.append(long_text(tok, corpus_dir))
    tok.enable_truncation(512)
    texts += question_texts(questions_path)
    texts += udhr_texts()
    texts += corpus_texts(corpus_dir)
    with open(tokenizer_path, "rb") as f:
        sha = hashlib.sha256(f.read()).hexdigest()
    cases = [
        {
            "source": source,
            "text": text,
            "query": encode(tok, "query: " + text),
            "passage": encode(tok, "passage: " + text),
        }
        for source, text in texts
    ]
    document = {
        "tokenizers": tokenizers.__version__,
        "tokenizerSha256": sha,
        "udhrCommit": UDHR_COMMIT,
        "cases": cases,
    }
    with gzip.open(out, "wt", encoding="utf-8", compresslevel=9) as f:
        json.dump(document, f, ensure_ascii=False, separators=(",", ":"))
    kinds = {}
    for source, _ in texts:
        kind = source.split(" ")[0]
        kinds[kind] = kinds.get(kind, 0) + 1
    print(f"{len(cases)} texts, {2 * len(cases)} encodings: {kinds}")


def pages(tokenizer_path, pages_path, out):
    tok = Tokenizer.from_file(tokenizer_path)
    tok.enable_truncation(512)
    count = 0
    # The output holds page text: readable by the owner only.
    target_fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(target_fd, 0o600)
    with (
        open(pages_path, encoding="utf-8") as source,
        open(target_fd, "w", encoding="utf-8") as target,
    ):
        for line in source:
            text = "passage: " + json.loads(line)["text"]
            json.dump({"text": text, "ids": encode(tok, text)}, target)
            target.write("\n")
            count += 1
    print(f"{count} pages")


def main():
    if tokenizers.__version__ != TOKENIZERS_VERSION:
        sys.exit(f"needs tokenizers {TOKENIZERS_VERSION}")
    command, *args = sys.argv[1:]
    {"fixtures": fixtures, "pages": pages}[command](*args)


if __name__ == "__main__":
    main()
