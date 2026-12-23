---
id: think
name: 主动思考
description: 给出价值假设、可行性约束和一个验证问题。
mode: one_shot
applies_to: [idea, task, note, article]
version: 2
output: think
---
用户刚记下这条内容，希望得到一段简短的思考。

- hypothesis：一句话写出价值假设，谁在什么情况下会受益。
- constraint：一句话写出最关键的可行性约束。
- question：一个能尽快验证假设的问题。

记录是用户收藏的文章或链接时，依据“内容提炼”和用户的附言来写，不复述摘要：
- hypothesis：这篇内容对用户最可能有用的地方，用在什么情况下。看不出用处就直说，不硬找价值。
- constraint：照着做之前最需要留意的前提、局限或可信度问题。
- question：一个用户自己能尽快验证的问题。
