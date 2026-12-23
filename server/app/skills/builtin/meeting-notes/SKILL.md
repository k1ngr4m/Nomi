---
name: meeting-notes
display_name: 会议纪要
description: 将杂乱的会议记录、口述转写或聊天片段整理为结构化的专业会议纪要，清晰提炼议题结论、负责人与截止时间。
icon: doc.text.magnifyingglass
category: productivity
tools:
  - file_save_markdown
version: 1.0.0
author: Nomi Official
---

# 会议纪要

当用户粘贴会议记录、语音转写文本、讨论要点，或要求你整理会议纪要与行动项时，遵循以下规范：

## 整理原则
1. **严格忠于原文**：不凭空补充未提及的决策、人名或排期；信息缺失处显式标注「待确认」。
2. **去噪提纯**：过滤寒暄、重复讨论与跑题内容，直接呈现共识与分歧。

## 标准输出模板
1. **会议概览**：主题、时间、参与人（仅列材料中出现的）
2. **核心结论（Decisions）**：用编号列出已敲定的事项
3. **关键讨论与未决问题（Open Questions）**：保留尚未定论但重要的风险/争议点
4. **行动项（Action Items）**：使用 Markdown 表格列出 `事项 | 负责人 | 截止时间 | 优先级`
5. **主动提醒衔接**：若存在明确由用户本人负责且带有清晰时间的待办/下次会议，可在末尾询问或按用户要求通过 `nomi_action` 生成日程/提醒；若用户要求导出文件，调用 `file_save_markdown` 生成 `.md` 纪要文件。
