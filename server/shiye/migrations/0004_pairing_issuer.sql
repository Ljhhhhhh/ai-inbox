-- 撤销设备时，它签发但尚未使用的配对码一并作废
ALTER TABLE pairing_codes ADD COLUMN created_by uuid;
