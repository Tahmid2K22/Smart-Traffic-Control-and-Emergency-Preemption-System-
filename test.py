"""Local NID scanner harness.

Mirrors the prompt used by the app (`lib/services/nid_service.dart`) so the
prompt can be tuned against real card photos before rebuilding.

Usage (PowerShell):
    $env:GROQ_API_KEY = "gsk_..."
    python test.py image.png
    python test.py image1.png image2.png
"""

import base64
import json
import os
import sys

from groq import Groq

# Must be a vision-capable Groq model: https://console.groq.com/docs/models
MODEL = os.environ.get("GROQ_VISION_MODEL", "qwen/qwen3.8-27b")

PROMPT = """You are a strict document verifier for Bangladesh National ID (NID) cards.

STEP 1 - VALIDATE. The image is valid ONLY if ALL of these are true:
1. It is the FRONT side of a Bangladesh NID card (smart card or old laminated card).
2. It shows the header "Government of the People's Republic of Bangladesh".
3. It shows the title "National ID Card" / "National ID".
4. It has the holder's photo, a Name line, a Date of Birth line and an "ID NO" / "NID No" line.
5. The NID number has exactly 10, 13 or 17 digits.
6. The date of birth is a real date (not in the future, holder not older than 120 years).

Mark it INVALID if any of these apply:
- back side of the card, or another document (passport, driving licence, birth certificate, voter slip, TIN certificate, NID application slip)
- a screenshot of a website or app, a plain text document, or an unrelated photo
- a blank, sample, specimen, mock-up or template card (e.g. "John Doe", "Sample", all-zero numbers)
- fields missing, cropped, covered by fingers/stickers, or too blurry to read
- signs of editing: mismatched fonts, misaligned text, visible overlays

STEP 2 - EXTRACT (only if valid). Read the printed values, never guess:
- name_en: holder's name in English exactly as printed (the "Name" line, NOT Father/Mother).
- name_bn: holder's name in Bangla exactly as printed.
- dob: Date of Birth in YYYY-MM-DD format.
- nid_number: digits only, no spaces.
Use null for any field you cannot read with certainty.

OUTPUT: reply with ONLY one JSON object, no extra text.
If invalid: {"valid": false, "reason": "<not_nid|back_side|screenshot|blank_or_sample|unreadable|edited>"}
If valid: {"valid": true, "name_en": "...", "name_bn": "...", "dob": "YYYY-MM-DD", "nid_number": "..."}"""


def scan(client: Groq, path: str) -> dict:
    with open(path, "rb") as handle:
        image = base64.b64encode(handle.read()).decode("utf-8")

    response = client.chat.completions.create(
        model=MODEL,
        # Qwen 3.8 is a reasoning model; "none" forces instruct mode so the
        # reply is pure JSON (needs a recent `groq` SDK).
        reasoning_effort="none",
        temperature=0,
        response_format={"type": "json_object"},
        messages=[
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": PROMPT},
                    {
                        "type": "image_url",
                        "image_url": {"url": f"data:image/jpeg;base64,{image}"},
                    },
                ],
            }
        ],
    )

    content = response.choices[0].message.content or "{}"
    try:
        return json.loads(content)
    except json.JSONDecodeError:
        print(f"!! {path}: model returned non-JSON:\n{content}")
        return {"raw": content}


def main(paths: list[str]) -> int:
    api_key = os.environ.get("GROQ_API_KEY")
    if not api_key:
        print("GROQ_API_KEY is not set.")
        return 1

    client = Groq(api_key=api_key)
    for path in paths:
        print(f"== {path} ==")
        print(json.dumps(scan(client, path), indent=2, ensure_ascii=False))
        print()
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python test.py <image> [more images...]")
        raise SystemExit(2)
    raise SystemExit(main(sys.argv[1:]))
