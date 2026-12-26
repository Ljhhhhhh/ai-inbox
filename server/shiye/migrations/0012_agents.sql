-- Agent 与普通设备共用一张表，令牌用途分开。旧数据都是普通设备。
ALTER TABLE devices ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'client' CHECK (kind IN ('client','agent'));
ALTER TABLE devices ADD COLUMN IF NOT EXISTS access text CHECK (access IN ('read','manage'));
