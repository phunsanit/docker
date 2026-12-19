#!/usr/bin/env bash
set -euo pipefail

# 1. หา Path ของโฟลเดอร์ scripts แบบคงชื่อ symlink ไว้ (Logical path)
# ใช้ BASH_SOURCE[0] เพื่อให้ทำงานได้ถูกต้องแม้ถูกเรียกผ่าน source จากไฟล์อื่น
CALLER_SCRIPT="${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}"
SCRIPT_DIR="$(cd "$(dirname "$CALLER_SCRIPT")" && pwd -L)"

# 2. ถอยกลับ 1 ชั้นเพื่อไปยังโฟลเดอร์หลักของโปรเจกต์ (เช่น /Users/common/Docker/app_wordpress_72)
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
ENV_FILE="${PROJECT_DIR}/.env"

# 3. ตรวจสอบไฟล์ .env
if [ ! -f "$ENV_FILE" ]; then
    echo "Error: .env file not found at $ENV_FILE" >&2
    exit 1
fi

# 4. โหลดค่าตัวแปรจาก .env อย่างปลอดภัย (รองรับค่าที่มีเครื่องหมาย $ หรือช่องว่าง)
while IFS= read -r line || [ -n "$line" ]; do
    # ข้ามบรรทัดว่างและคอมเมนต์ (#)
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

    # แยกชื่อตัวแปรและค่า
    if [[ "$line" =~ ^([a-zA-Z_][a-zA-Z0-9_]*)=(.*)$ ]]; then
        key="${BASH_REMATCH[1]}"
        val="${BASH_REMATCH[2]}"

        # ลบเครื่องหมายคำพูด ' หรือ " ที่ครอบหัวท้ายออก (ถ้ามี)
        if [[ "$val" =~ ^\'(.*)\'$ ]]; then
            val="${BASH_REMATCH[1]}"
        elif [[ "$val" =~ ^\"(.*)\"$ ]]; then
            val="${BASH_REMATCH[1]}"
        fi

        export "$key=$val"
    fi
done < "$ENV_FILE"

# 5. ย้ายตำแหน่งการทำงานไปที่โฟลเดอร์หลักของโปรเจกต์เสมอ
cd "$PROJECT_DIR"
