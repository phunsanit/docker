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

# ==============================================================================
# TAXONOMY ID MERGE CONFIGURATION
# ==============================================================================
CATEGORY_ID_MERGE_MAP = {
	# ตัวอย่าง: 15: 10,  # ย้ายหมวดหมู่ ID 15 ไปรวมที่ ID 10
}

TAG_ID_MERGE_MAP = {
	# ตัวอย่าง: 88: 42,  # ย้ายแท็ก ID 88 ไปรวมที่ ID 42
}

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

# ==============================================================================
# TAXONOMY ID MERGING ENGINE
# ==============================================================================

def merge_taxonomy_by_id(taxonomy_type, id_map):
	if not id_map:
		return

	param_name = "categories" if taxonomy_type == "categories" else "tags"
	print(f"🔄 เริ่มต้นกระบวนการยุบรวม {taxonomy_type} ผ่าน ID List... - wp_loop_taxonomy_merge_mapping.py:99")

	for old_id, target_id in id_map.items():
		old_id = int(old_id)
		target_id = int(target_id)

		if old_id == target_id:
			continue

		print(f"🔗 กำลังย้ายความสัมพันธ์จาก {taxonomy_type} ID {old_id} ไปรวมที่ ID {target_id}... - wp_loop_taxonomy_merge_mapping.py:108")

		page = 1
		posts_to_migrate = []

		while True:
			posts_url = f"{WP_SITE_URL}/wp-json/wp/v2/posts?{param_name}={old_id}&per_page={POSTS_PER_PAGE}&page={page}"
			try:
				res = requests.get(posts_url, headers=get_headers(), auth=(WP_USERNAME, WP_APP_PASSWORD), timeout=HTTP_TIMEOUT_REQUESTS)
				if res.status_code == 200:
					data = res.json()
					if not data:
						break
					posts_to_migrate.extend(data)
					page += 1
				else:
					break
			except Exception as e:
				print(f"❌ [Fetch Posts Error]: {e} - wp_loop_taxonomy_merge_mapping.py:126")
				break

		for post in posts_to_migrate:
			p_id = post["id"]
			current_terms = post.get(param_name, [])
			new_terms = [t for t in current_terms if t != old_id]
			if target_id not in new_terms:
				new_terms.append(target_id)

			update_url = f"{WP_SITE_URL}/wp-json/wp/v2/posts/{p_id}"
			payload = {param_name: new_terms}
			try:
				res = requests.post(update_url, json=payload, headers=get_headers(), auth=(WP_USERNAME, WP_APP_PASSWORD), timeout=HTTP_TIMEOUT_UPDATE)
				if res.status_code in [200, 201]:
					print(f"✅ ย้ายความสัมพันธ์ Post ID {p_id} สำเร็จ ({taxonomy_type}) - wp_loop_taxonomy_merge_mapping.py:141")
				else:
					print(f"❌ ย้ายความสัมพันธ์ Post ID {p_id} ไม่สำเร็จ (Status: {res.status_code}) - wp_loop_taxonomy_merge_mapping.py:143")
			except Exception as e:
				print(f"❌ [Update Post Error]: {e} - wp_loop_taxonomy_merge_mapping.py:145")
			time.sleep(REQUEST_DELAY_SECONDS)

		delete_url = f"{WP_SITE_URL}/wp-json/wp/v2/{taxonomy_type}/{old_id}?force=true"
		try:
			res = requests.delete(delete_url, headers=get_headers(), auth=(WP_USERNAME, WP_APP_PASSWORD), timeout=HTTP_TIMEOUT_UPDATE)
			if res.status_code in [200, 201]:
				print(f"🗑️ ลบ {taxonomy_type} ID {old_id} ออกจากระบบเรียบร้อยแล้ว - wp_loop_taxonomy_merge_mapping.py:152")
		except Exception as e:
			print(f"❌ [Delete Term Error]: {e} - wp_loop_taxonomy_merge_mapping.py:154")

# ==============================================================================
# MAIN SEQUENTIAL ENGINE (First to Last Post)
# ==============================================================================

def process_wordpress_posts():
	print("= - wp_loop_taxonomy_merge_mapping.py:161" * SEPARATOR_LENGTH)
	print("🔍 WordPress Sequential Post Processor & ID Taxonomy Merger - wp_loop_taxonomy_merge_mapping.py:162")
	print(f"🌐 Target Site: {WP_SITE_URL} | User: {WP_USERNAME} - wp_loop_taxonomy_merge_mapping.py:163")
	print("= - wp_loop_taxonomy_merge_mapping.py:164" * SEPARATOR_LENGTH)

	if not WP_APP_PASSWORD:
		print("❌ [Config Error] ไม่พบ Application Password ในไฟล์ .env กรุณาตรวจสอบการตั้งค่า - wp_loop_taxonomy_merge_mapping.py:167")
		return

	# 1. ทำการยุบรวม Category และ Tag ตาม ID ที่กำหนด
	merge_taxonomy_by_id("categories", CATEGORY_ID_MERGE_MAP)
	merge_taxonomy_by_id("tags", TAG_ID_MERGE_MAP)

	print("\n - wp_loop_taxonomy_merge_mapping.py:174" + "=" * SEPARATOR_LENGTH)
	all_posts = []
	page = 1
	status_params = "status=publish,future,draft"

	print("📥 กำลังดึงข้อมูลบทความทั้งหมดจากระบบ... - wp_loop_taxonomy_merge_mapping.py:179")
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
			print(f"❌ [Fetch Error]: {e} - wp_loop_taxonomy_merge_mapping.py:193")
			break

	# เรียงลำดับโพสต์จากน้อยไปมากตาม ID (หน้าแรกไปจนถึงหน้าสุดท้าย)
	all_posts = sorted(all_posts, key=lambda x: x.get("id", 0))
	print(f"📦 ดึงข้อมูลและจัดเรียงลำดับสำเร็จ ทั้งหมด {len(all_posts)} บทความ (เรียงจาก Post แรก > สุดท้าย)\n - wp_loop_taxonomy_merge_mapping.py:198")

	processed_count = 0

	# 2. วนลูปเรียกและตรวจสอบโพสต์ทีละตัวตามลำดับตั้งแต่ตัวแรกจนถึงตัวสุดท้าย
	for post in all_posts:
		p_id = post.get("id")
		p_status = post.get("status")
		raw_title = post.get("title", {}).get("rendered", "")
		title_text = clean_title_string(raw_title)

		raw_content = post.get("content", {}).get("rendered", "").strip()
		clean_content = re.sub(r'<[^>]*>', '', raw_content).strip()

		print(f"📌 [Processing] Post ID: {p_id} ({p_status}) | Title: '{title_text}' | Content Length: {len(clean_content)} chars - wp_loop_taxonomy_merge_mapping.py:212")

		# ตัวอย่างการใส่เงื่อนไขจัดการโพสต์แต่ละตัวตามลำดับ (สามารถเพิ่ม Logic เพิ่มเติมตรงนี้ได้ตามต้องการ)
		# เช่น ถ้าต้องการเช็คเงื่อนไขอะไรเพิ่มเติมในแต่ละโพสต์ สามารถเขียนต่อตรงนี้ได้เลย

		processed_count += 1
		time.sleep(0.1) # หน่วงเวลาเล็กน้อยระหว่างวนลูป

	# 3. รายงานผลสรุป
	print("\n - wp_loop_taxonomy_merge_mapping.py:221" + "=" * SEPARATOR_LENGTH)
	print(f"🎉 ดำเนินการตรวจสอบและประมวลผลครบถ้วนทั้งหมด {processed_count} บทความเรียบร้อยแล้ว - wp_loop_taxonomy_merge_mapping.py:222")
	print("= - wp_loop_taxonomy_merge_mapping.py:223" * SEPARATOR_LENGTH)

if __name__ == "__main__":
	process_wordpress_posts()