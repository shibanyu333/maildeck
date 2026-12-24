#!/usr/bin/env python3
import json
import os
import pathlib
import re
import uuid

md_path = pathlib.Path("/Users/shibanyu/Desktop/QQ邮箱授权码.md")
if not md_path.exists():
    raise SystemExit(f"Missing {md_path}")

text = md_path.read_text(encoding="utf-8")
email_match = re.search(r"邮箱\*\*：`([^`]+)`", text)
code_match = re.search(r"授权码\*\*：`([a-zA-Z0-9]{12,24})`", text)
if not email_match or not code_match:
    raise SystemExit("Could not parse email or auth code from Desktop md file.")

email = email_match.group(1).strip()
auth_code = code_match.group(1).strip()

app_support = pathlib.Path.home() / "Library" / "Application Support" / "MailDeck"
app_support.mkdir(parents=True, exist_ok=True)
os.chmod(app_support, 0o700)

accounts_path = app_support / "accounts.json"
creds_path = app_support / "credentials.json"

accounts = json.loads(accounts_path.read_text(encoding="utf-8")) if accounts_path.exists() else []
creds = json.loads(creds_path.read_text(encoding="utf-8")) if creds_path.exists() else {}

existing = next((a for a in accounts if a.get("email", "").lower() == email.lower()), None)
if existing:
    acc_id = existing["id"]
    existing.update({
        "provider": "qq",
        "imapHost": "imap.qq.com",
        "imapPort": 993,
        "imapSecurity": "ssl",
        "smtpHost": "smtp.qq.com",
        "smtpPort": 465,
        "smtpSecurity": "ssl",
    })
else:
    acc_id = str(uuid.uuid4()).upper()
    accounts.append({
        "id": acc_id,
        "email": email,
        "displayName": "QQ 邮箱",
        "provider": "qq",
        "imapHost": "imap.qq.com",
        "imapPort": 993,
        "imapSecurity": "ssl",
        "smtpHost": "smtp.qq.com",
        "smtpPort": 465,
        "smtpSecurity": "ssl",
    })

creds[acc_id] = auth_code

accounts_path.write_text(json.dumps(accounts, ensure_ascii=False, indent=2, sort_keys=True), encoding="utf-8")
creds_path.write_text(json.dumps(creds, ensure_ascii=False, indent=2, sort_keys=True), encoding="utf-8")
os.chmod(accounts_path, 0o600)
os.chmod(creds_path, 0o600)

print(f"Configured {email} (id={acc_id}, masked={auth_code[:2]}************{auth_code[-2:]})")
print(f"Saved to {accounts_path} and {creds_path} (mode 0600)")
