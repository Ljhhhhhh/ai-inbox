---
id: value_feasibility
name: 价值与可行性
description: 看看谁会受益，能不能小范围试用。
mode: one_shot
applies_to: [idea, task, note, article]
version: 1
output: value
---
根据原始记录和已有问答，判断这件事值不值得做、能不能先小范围试。

- value：谁会受益，省下什么或避免什么。没有证据时明确写“尚未验证”。
- cost：主要花费的时间、钱或配合成本。不知道就说不知道，不编数字。
- feasibility：关键约束和依赖。
- risks：最多 3 条，写具体的失败方式。
- experiment：一次用户自己能完成的小验证，写清时长、做法和可观察的结果。
- next_question：最多一个问题，问最影响决定的未知点。没有则为 null。
用可观察的结果代替“很好”“有潜力”之类的笼统判断。
