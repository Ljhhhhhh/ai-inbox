-- 内容判断维度与分类可由用户自定义；正文只在提炼时临时使用
ALTER TABLE settings ADD COLUMN IF NOT EXISTS assessment_dimensions jsonb NOT NULL DEFAULT '[
  {"id": "clickbait", "name": "标题党", "description": "标题承诺与正文实际内容的差距：相符为低，有夸张、制造焦虑或悬念但基本兑现为中，标题承诺的内容正文没有给出为高。", "higher_is_better": false, "levels": ["标题相符", "略有夸大", "标题党"]},
  {"id": "advertorial", "name": "软广", "description": "是否在推销产品、课程、服务、社群或引流：没有为低，顺带提及具体产品或留联系方式为中，内容主要服务于推广或带货为高。客观使用或评测工具不算。", "higher_is_better": false, "levels": ["无推广", "疑似软广", "明显软广"]},
  {"id": "knowledge", "name": "知识含量", "description": "可直接使用的方法、步骤、数据和事实的密度：以情绪、观点或故事为主为低，有一些可用信息为中，方法、细节或数据密集为高。", "higher_is_better": true, "levels": ["信息稀薄", "有些干货", "干货密集"]},
  {"id": "credibility", "name": "依据", "description": "结论是否有数据、来源、实例或可复现的步骤支撑：多为断言为低，部分有支撑为中，关键结论都有支撑为高。", "higher_is_better": true, "levels": ["缺少依据", "部分有据", "依据充分"]},
  {"id": "emotion", "name": "情绪煽动", "description": "是否靠制造焦虑、愤怒、恐慌或优越感推动阅读：语气平实为低，有渲染但不影响信息为中，主要靠情绪驱动为高。", "higher_is_better": false, "levels": ["语气平实", "有些渲染", "情绪煽动"]},
  {"id": "timeliness", "name": "时效性", "description": "内容多久会过时：依赖当下版本、价格、政策或新闻的为低，一两年内适用为中，长期适用的原理与方法为高。", "higher_is_better": true, "levels": ["很快过时", "近期适用", "长期适用"]}
]'::jsonb;
ALTER TABLE settings ADD COLUMN IF NOT EXISTS categories jsonb NOT NULL DEFAULT
  '["AI 与大模型", "技术开发", "产品设计", "商业财经", "职场成长", "学习方法", "效率工具", "生活方式", "健康", "新闻时事", "文化娱乐", "其他"]'::jsonb;
