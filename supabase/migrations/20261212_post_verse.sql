-- 진실한숲 통독: 나눔과 질문에 구절 붙이기
-- 앱 본문에서 절을 눌러 나눔이나 질문을 쓰면, 글에 그 구절의 위치만 함께 남긴다.
-- 성경 본문 글자는 저장하지 않고 'LUK.15.20' 또는 'LUK.15.20-24' 같은 위치 표시만 둔다.

alter table public.posts add column verse text
  check (verse is null or verse ~ '^[1-3A-Z][A-Z0-9]{2}\.[0-9]{1,3}\.[0-9]{1,3}(-[0-9]{1,3})?$');
