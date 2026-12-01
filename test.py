import base64, json
from groq import Groq

client = Groq(api_key=os.environ["GROQ_API_KEY"])

PROMPT = """You are a strict document verifier for Bangladesh National ID (NID) cards.

STEP 1 - VALIDATE. The image is valid ONLY if ALL of these are true:
1. It is the FRONT side of a Bangladesh NID card (smart card or old laminated card).
2. It shows the header "Government of the People's Republic of Bangladesh" / "গণপ্রজাতন্ত্রী বাংলাদেশ সরকার".
3. It shows the title "National ID Card" / "জাতীয় পরিচয় পত্র".
4. It has a holder's photo, a Name line, a Date of Birth line and an "ID NO" / "NID No" line.
5. The NID number has exactly 10, 13 or 17 digits.
6. The date of birth is a real date (not in the future, person not older than 120 years).
7. The text looks natural: consistent fonts, aligned fields, no pasted or overlapping text, no blur that hides the key fields.

Mark it INVALID if any of these apply:
- back side of the card, or a different document (passport, driving license, birth certificate, voter slip, TIN certificate, NID application/correction slip)
- a screenshot of a website or app, a plain text document, or an unrelated photo
- a blank, sample, specimen, mock-up or template card (e.g. placeholder names like "John Doe", "Sample", or all-zero / 1234567890 style numbers)
- fields are missing, cropped, covered by fingers/stickers, or too blurry to read
- signs of editing: mismatched fonts, misaligned text, visible overlays or inconsistent photo quality

STEP 2 - EXTRACT (only if valid). Return ONLY:
- name: holder's name in English exactly as printed (the "Name" line, NOT Father/Mother). If no English name exists, use the Bangla name.
- dob: Date of Birth in YYYY-MM-DD format.
- nid_number: digits only, no spaces.
Use null for any field you cannot read with certainty. Never guess or invent values.

OUTPUT: reply with ONLY one JSON object, no extra text.
If invalid: {"valid": false, "reason": "<short reason>"}
If valid: {"valid": true, "name": "...", "dob": "YYYY-MM-DD", "nid_number": "..."}"""

with open("image1.png", "rb") as f:
    image = base64.b64encode(f.read()).decode("utf-8")

response = client.chat.completions.create(
    model="qwen/qwen3.8-27b",
    temperature=0,
    response_format={"type": "json_object"},
    messages=[{
        "role": "user",
        "content": [
            {"type": "text", "text": PROMPT},
            {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{image}"}},
        ],
    }],
)

print(json.dumps(json.loads(response.choices[0].message.content), indent=2, ensure_ascii=False))