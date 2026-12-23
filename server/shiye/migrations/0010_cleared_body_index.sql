-- 用户清空正文后，此前按原文建的正文片段不再供检索。原文字段本身保留。
DELETE FROM chunks c USING items i
WHERE i.id = c.item_id AND i.body_edited AND btrim(i.body_text, E' \t\r\n') = '' AND c.field = 'body';
