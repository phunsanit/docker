#!/usr/bin/env python3
import os
import requests
import time
import re
import html

# ==============================================================================
# CONFIGURATION & ENVIRONMENT SETUP (.env)
# ==============================================================================
ENV_PATH = ".env"

# Constants (Replacing Magic Numbers)
HTTP_TIMEOUT_REQUESTS = 20
HTTP_TIMEOUT_UPDATE = 15
POSTS_PER_PAGE = 100
MIN_CONTENT_LENGTH = 50
REQUEST_DELAY_SECONDS = 1
SEPARATOR_LENGTH = 100

def load_env_file(filepath):
	if os.path.exists(filepath):
		with open(filepath, "r", encoding="utf-8") as f:
			for line in f:
				line = line.strip()
				if not line or line.startswith("#") or "=" not in line:
					continue
				key, val = line.split("=", 1)
				val = val.strip().strip("'\"")
				os.environ[key.strip()] = val

load_env_file(ENV_PATH)

# ดึงค่าจาก .env หรือใช้ค่าสำรอง
raw_url = os.getenv("WP_URL") or os.getenv("WP_SITE_URL") or os.getenv("WP_HOME") or "https://pitt.plusmagi.com"
if not raw_url.startswith("http://") and not raw_url.startswith("https://"):
	raw_url = f"https://{raw_url}"
WP_SITE_URL = raw_url.rstrip("/")

WP_APP_PASSWORD = (
	os.getenv("WP_APPLICATION_PASSWORD")
	or os.getenv("WP_APP_PASSWORD")
	or ""
).strip()

CANDIDATE_USERS = []
for u in [os.getenv("WP_APPLICATION_USER"), os.getenv("WP_ADMIN_USER"), "phunsanit", "pitt"]:
	if u and u not in CANDIDATE_USERS:
		CANDIDATE_USERS.append(u)

WP_USERNAME = CANDIDATE_USERS[0] if CANDIDATE_USERS else "pitt"
WP_OAUTH_CLIENT_ID = os.getenv("WP_OAUTH_CLIENT_ID", "wp_aH78xBWWNV1AOCQ7kpQKZ8Vc")

# ==============================================================================
# ATOMIC & DEEP-DIVE PREDEFINED TITLES DIRECTORY
# ==============================================================================
PREDEFINED_TITLES = [
"Astra Linux",
"Windows: การใช้ Digital License (สิทธิ์ดิจิทัล) ที่ผูกกับบัญชี Microsoft (Microsoft Account)",
"Windows: การใช้ Product Key (รหัสผลิตภัณฑ์ 25 หลัก)",
"Windows: การ Activate ผ่านการอัปเกรดมาจาก Windows 10 แท้",
"Windows: วิธีการเข้าไปที่เมนู Activation (Settings > System > Activation)",
"Windows: วิธีการกดปุ่ม Change product key เพื่อใส่รหัสใหม่",
"Windows: วิธีการกด Troubleshoot เมื่อเกิดปัญหาเปิดใช้งานไม่ผ่าน",
"Windows is activated with a digital license: เปิดใช้งานแล้วด้วยสิทธิ์ดิจิทัล",
"Windows is activated with a digital license linked to your Microsoft account: เปิดใช้งานแล้วและผูกกับเมล Microsoft เรียบร้อย",
"Windows is not activated: ยังไม่ได้เปิดใช้งาน (จะมีลายน้ำเตือนที่มุมขวาล่างและปรับแต่ง Personalization ไม่ได้)",
"Windows: Error Codes ทั่วไป: เช่น 0x803FA067, 0xC004C003, หรือ 0xC004F050",
"Windows: เปลี่ยนฮาร์ดแวร์หลัก (เช่น เปลี่ยน Mainboard หรือ CPU): วิธีใช้ตัวเลือก I changed hardware on this device recently เพื่อดึงสิทธิ์กลับมา",
"Windows: ปัญหาติดลายน้ำ (Watermark): แนวทางการแก้ไขเมื่อสถานะหลุดหลังจากการอัปเดตระบบ",
"Windows: ย้าย License จากเครื่องเก่ามาเครื่องใหม่ทำอย่างไร?",
"Windows 11 Home กับ Pro ใช้ Product Key ข้ามกันได้ไหม?",
"Windows: จำเป็นต้อง Activate ทันทีที่ติดตั้งเสร็จหรือไม่ (สามารถใช้งานแบบไม่ใส่คีย์ได้ชั่วคราวไหม)?",
]

# ==============================================================================
# HELPER FUNCTIONS
# ==============================================================================

def get_headers():
	headers = {
		"Content-Type": "application/json"
	}
	if WP_OAUTH_CLIENT_ID:
		headers["X-OAuth-Client-ID"] = WP_OAUTH_CLIENT_ID
	return headers

def clean_title_string(title):
	text = html.unescape(title).strip()
	text = re.sub(r'&#\d+;', '', text)
	return text

def is_integer_title(title):
	return clean_title_string(title).isdigit()

def generate_slug_from_title(title):
	slug_text = re.sub(r'[^\w\s\u0e00-\u0e7f-]', '', title).strip()
	slug_text = re.sub(r'[\s_]+', '-', slug_text)
	return slug_text.lower()

def update_post_title(post_id, new_title):
	url = f"{WP_SITE_URL}/wp-json/wp/v2/posts/{post_id}"
	slug = generate_slug_from_title(new_title)

	payload = {
		"title": new_title,
		"slug": slug
	}
	try:
		res = requests.post(url, json=payload, headers=get_headers(), auth=(WP_USERNAME, WP_APP_PASSWORD), timeout=HTTP_TIMEOUT_UPDATE)
		return res.status_code in [200, 201]
	except Exception as e:
		print(f"❌ [Update Error] Post ID {post_id}: {e} - wp_loop_pre_title.py:113")
		return False

# ==============================================================================
# MAIN DEDUPLICATION ENGINE (Stop when empty)
# ==============================================================================

def process_duplicate_and_integer_titles():
	print("= - wp_loop_pre_title.py:121" * SEPARATOR_LENGTH)
	print("🔍 WordPress Duplicate & Integer Title Analyzer/Fixer (ENV Enabled) - wp_loop_pre_title.py:122")
	print(f"🌐 Target Site: {WP_SITE_URL} | User: {WP_USERNAME} - wp_loop_pre_title.py:123")
	print("= - wp_loop_pre_title.py:124" * SEPARATOR_LENGTH)

	if not WP_APP_PASSWORD:
		print("❌ [Config Error] ไม่พบ Application Password ในไฟล์ .env กรุณาตรวจสอบการตั้งค่า - wp_loop_pre_title.py:127")
		return

	all_posts = []
	page = 1
	status_params = "status=publish,future,draft"

	print("📥 กำลังดึงข้อมูลบทความทั้งหมดจากระบบเพื่อตรวจสอบ... - wp_loop_pre_title.py:134")
	while True:
		url = f"{WP_SITE_URL}/wp-json/wp/v2/posts?{status_params}&per_page={POSTS_PER_PAGE}&page={page}&orderby=id&order=asc"
		try:
			res = requests.get(url, headers=get_headers(), auth=(WP_USERNAME, WP_APP_PASSWORD), timeout=HTTP_TIMEOUT_REQUESTS)
			if res.status_code == 200:
				data = res.json()
				if not data:
					break
				all_posts.extend(data)
				page += 1
			else:
				break
		except Exception as e:
			print(f"❌ [Fetch Error]: {e} - wp_loop_pre_title.py:148")
			break

	print(f"📦 ดึงข้อมูลสำเร็จ ทั้งหมด {len(all_posts)} บทความ - wp_loop_pre_title.py:151")

	# 1. รวบรวม Title ที่ถูกใช้อยู่แล้วในระบบ
	used_titles = set()
	title_occurrences = {}

	for post in all_posts:
		t = clean_title_string(post.get("title", {}).get("rendered", ""))
		used_titles.add(t)
		if t not in title_occurrences:
			title_occurrences[t] = []
		title_occurrences[t].append(post)

	# 2. คัดเลือกเฉพาะ Title จาก PREDEFINED_TITLES ที่ยังไม่เคยถูกใช้บนเว็บเลย
	unique_predefined = list(dict.fromkeys(PREDEFINED_TITLES))
	available_titles = [t for t in unique_predefined if t not in used_titles]

	print(f"💡 หัวข้อทั้งหมดในคลัง: {len(unique_predefined)} หัวข้อ - wp_loop_pre_title.py:168")
	print(f"💡 หัวข้อสำรองที่ 'พร้อมใช้งาน' (ยังไม่ถูกใช้บนเว็บ): {len(available_titles)} หัวข้อ - wp_loop_pre_title.py:169")

	titles_with_content_duplicates = []
	updated_count = 0
	stop_flag = False

	# 3. วนลูปสแกนและเปลี่ยน Title
	for title_text, post_list in title_occurrences.items():
		if stop_flag:
			break

		if is_integer_title(title_text) or len(post_list) > 1:
			posts_to_process = post_list if is_integer_title(title_text) else post_list[1:]

			for post in posts_to_process:
				p_id = post.get("id")
				p_status = post.get("status")
				raw_content = post.get("content", {}).get("rendered", "").strip()
				clean_content = re.sub(r'<[^>]*>', '', raw_content).strip()

				has_content = len(clean_content) > MIN_CONTENT_LENGTH

				if has_content and not is_integer_title(title_text):
					titles_with_content_duplicates.append({
						"id": p_id,
						"title": title_text,
						"status": p_status,
						"link": post.get("link", f"{WP_SITE_URL}/?p={p_id}")
					})
				else:
					# เช็คว่ามีหัวข้อสำรองเหลืออยู่ไหม
					if available_titles:
						new_title = available_titles.pop(0)
						print(f"🔄 [Fix] Post ID {p_id} ({p_status}) | เดิม: '{title_text}' > ใหม่: '{new_title}' - wp_loop_pre_title.py:202")
						if update_post_title(p_id, new_title):
							print("✅ เปลี่ยน Title และ Slug เรียบร้อย - wp_loop_pre_title.py:204")
							used_titles.add(new_title)
							updated_count += 1
						else:
							print("❌ [Update Error] ล้มเหลวในการอัปเดต - wp_loop_pre_title.py:208")
						time.sleep(REQUEST_DELAY_SECONDS)
					else:
						print("\n⛔ [STOP Warning] หัวข้อใน PREDEFINED_TITLES ถูกใช้งานจนหมดแล้ว! สคริปต์หยุดทำงานทันที - wp_loop_pre_title.py:211")
						stop_flag = True
						break

	# 4. รายงานผลสรุป
	print("\n - wp_loop_pre_title.py:216" + "=" * SEPARATOR_LENGTH)
	print(f"🎉 ดำเนินการเสร็จสิ้น! อัปเดต Title ใหม่ไปทั้งหมด {updated_count} บทความ - wp_loop_pre_title.py:217")
	print("= - wp_loop_pre_title.py:218" * SEPARATOR_LENGTH)

	if titles_with_content_duplicates:
		print(f"\n⚠️ [Warning] พบบทความที่มี Title ซ้ำ แต่ 'มีเนื้อหาแล้ว' จำนวน {len(titles_with_content_duplicates)} รายการ - wp_loop_pre_title.py:221")
		print("= - wp_loop_pre_title.py:222" * 60)
		for item in titles_with_content_duplicates:
			print(f"📌 Post ID: {item['id']} | Status: {item['status']} - wp_loop_pre_title.py:224")
			print(f"Title: '{item['title']}' - wp_loop_pre_title.py:225")
			print(f"Link: {item['link']} - wp_loop_pre_title.py:226")
			print("" * 60)

if __name__ == "__main__":
	process_duplicate_and_integer_titles()