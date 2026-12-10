# Parity fixture sources

`fixtures.json.gz` holds text from openly licensed sources, each with the
ids Hugging Face `tokenizers` gives it. `tool/parity/generate.py` builds it.

## System Reference Document 5.1

This work includes material taken from the System Reference Document 5.1
("SRD 5.1") by Wizards of the Coast LLC and available at
https://dnd.wizards.com/resources/systems-reference-document. The SRD 5.1 is
licensed under the Creative Commons Attribution 4.0 International License
available at https://creativecommons.org/licenses/by/4.0/legalcode.

Text: `tool/searchbench/corpus/srd-5.1.txt` in
[searchlight](https://github.com/Jason-Holt-Digital/searchlight), whose
`ATTRIBUTION.md` records the source PDF and extraction. Pages, and
paragraphs split at blank lines, are used unchanged.

## Fate Core System Reference Document

This work is based on Fate Core System and Fate Accelerated Edition (found at
http://www.faterpg.com/), products of Evil Hat Productions, LLC, developed,
authored, and edited by Leonard Balsera, Brian Engard, Jeremy Keller, Ryan
Macklin, Mike Olson, Clark Valentine, Amanda Valentine, Fred Hicks, and Rob
Donoghue, and licensed for our use under the Creative Commons Attribution 3.0
Unported license (http://creativecommons.org/licenses/by/3.0/).

Text: `tool/searchbench/corpus/fate-core-srd.txt` in searchlight, used as
for the SRD 5.1.

## Universal Declaration of Human Rights

Translations of the Universal Declaration of Human Rights from the Office of
the United Nations High Commissioner for Human Rights:
https://www.ohchr.org/en/human-rights/universal-declaration/translations.
OHCHR's permission: "If UDHR translations or materials are reproduced, users
should make reference to this website as a source by providing a link."

The XML files come from the UDHR in XML project (formerly UDHR in Unicode,
https://github.com/eric-muller/udhr, commit
`e6a1b6f8cb048fba115d6b81bab47875a4eca0d8`), distributed under the Unicode
license (https://www.unicode.org/license.txt), whose full copyright and
permission notice is in `LICENSE-UNICODE` next to this file. The text of
every `title` and `para` element of 54 translations is used unchanged.
