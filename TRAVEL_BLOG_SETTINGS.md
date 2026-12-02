# 여행 블로그 설정

썸네일 앱과 블로그 작성 작업에서 함께 읽는 설정이다. 새 조사 항목의 설명은 [PLACE_INFO_FIELDS.md](PLACE_INFO_FIELDS.md)에 추가한다.

## 사진 준비

- 긴 변(px): 800
- 썸네일 폴더: _blog_thumbnails

## 포스팅 사진 선택

- 최소 사진 수: 20
- 목표 사진 수: 30
- 최대 사진 수: 34

세 값은 새 포스팅의 **선별 기준**이다. 기본 범위는 20~34장이고 30장을 목표로 한다. 최소·목표·최대는 여기서 수정할 수 있으며 `최소 ≤ 목표 ≤ 최대`로 둔다. 사진이 모자라거나 장면 구성이 특별한 경우에는 범위를 억지로 맞추지 말고 이유와 실제 예상 장수를 개요에서 알린다. 이미 저장된 글의 사진 배치는 설정 변경만으로 바뀌지 않는다. 이 범위는 사진 배치 앱의 업로드 제한이 아니라 채팅형 AI의 선별 기준이다.

긴 변은 320~2048px에서 지정한다. 기본값 800px을 권장한다. 크기를 바꾸면 다음 실행에서 해당 크기의 썸네일을 만든다. 원본은 변경하지 않는다.

## 웹에서 조사할 기본정보

- [x] `identity.official_name` 공식 장소명
- [x] `identity.road_address` 정확한 도로명 주소
- [x] `access.parking_available` 주차장 유무
- [x] `access.parking_location` 주차 위치와 동선
- [x] `access.parking_capacity` 주차 구획수
- [x] `access.parking_fee` 주차 요금
- [x] `access.public_transport` 대중교통
- [x] `admission.required` 입장료 유무
- [x] `admission.price_by_age` 나이별 입장료
- [x] `admission.age_rules` 나이 구분 기준
- [x] `admission.free_entry` 무료입장 기준
- [x] `admission.discounts` 입장료 혜택
- [x] `admission.multichild_discount` 다자녀 혜택
- [x] `admission.discount_limits` 할인 제한
- [x] `hours.open_close` 운영·입장 시간
- [x] `hours.closed_days` 휴무일
- [x] `booking.method` 예약 방법
- [x] `restaurant.address` 식당 도로명 주소 (식당 사진이 있을 때)

사진에서 식당·모노레일·전시 등 별도 장면이 확인되면 [PLACE_INFO_FIELDS.md](PLACE_INFO_FIELDS.md)의 해당 항목도 추가로 조사한다. 체크를 해제한 항목은 기본 조사에서 제외한다.
