-- 分类说明：帮助模型分对类。只给名称与默认分类相同的项补默认说明，不改动用户的分类列表。
ALTER TABLE settings ADD COLUMN IF NOT EXISTS category_notes jsonb NOT NULL DEFAULT '{}'::jsonb;
UPDATE settings s SET category_notes = coalesce((
  SELECT jsonb_object_agg(d.key, d.value)
  FROM jsonb_each_text('{
    "AI 与大模型": "大模型、智能体与 Agent 协作产品、AI 编程助手和 AI 工具、提示词、模型能力与行业进展",
    "技术开发": "编程语言、框架、架构、运维部署、数据库、开源项目和工程实践",
    "产品设计": "产品规划、用户研究、交互与视觉设计、增长和运营方法",
    "商业财经": "公司经营、创业、投资理财、市场行情、行业与宏观经济",
    "职场成长": "求职面试、沟通协作、团队管理、职业发展与晋升",
    "学习方法": "记忆、阅读、笔记、考试、语言学习和知识体系的方法",
    "效率工具": "不以 AI 为主的软件、硬件、快捷操作和自动化流程",
    "生活方式": "饮食烹饪、家居、出行旅游、购物消费、穿搭和日常经验",
    "健康": "医疗、疾病、营养、运动健身、睡眠和心理健康",
    "新闻时事": "新近发生的公共事件、政策法规和社会动态",
    "文化娱乐": "影视、音乐、游戏、书籍、艺术、历史人文和体育赛事",
    "其他": "上面任何一类都不合适时才使用"
  }'::jsonb) d
  WHERE s.categories ? d.key
), '{}'::jsonb);

-- 模型与转写用量：音频时长与上游返回的费用
ALTER TABLE ai_usage ADD COLUMN IF NOT EXISTS audio_seconds double precision;
ALTER TABLE ai_usage ADD COLUMN IF NOT EXISTS cost double precision;

-- 识别结果（配图、画面、语音转写）的 24 小时加密暂存，只用于重新提炼时免去重复调用
CREATE TABLE IF NOT EXISTS recognition_cache (
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  cache_key text NOT NULL,
  kind text NOT NULL,
  payload bytea NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (item_id, cache_key)
);
CREATE INDEX IF NOT EXISTS recognition_cache_expires ON recognition_cache (expires_at);
