---
name: spreadsheet
display_name: 表格分析
description: 解析 CSV 与 Excel (.xlsx) 表格附件，执行汇总统计、异常排查与对比分析，或将结构化数据导出为可下载的 Excel / CSV 文件。
icon: tablecells
category: document
tools:
  - table_read
  - table_export
version: 1.0.0
author: Nomi Official
---

# 表格分析

当用户上传 CSV / Excel 文件、要求统计数据或清洗表格，或要求把整理好的清单、预算、排期导出为 Excel / CSV 表格时，遵循以下规范：

## 解析与分析表格
1. 若用户上传了 `.csv` 或 `.xlsx` 文件，优先调用 `table_read` 工具读取工作表名称、表头、行数及样本/聚合数据。
2. 回答分析结论时做到：
   - 先给 **核心统计结论**（总计、均值、Top 项、同比/占比或异常值），数字精确，严禁编造不存在的行或数值。
   - 用简洁的 Markdown 表格呈现关键汇总结果。
   - 发现缺失值、重复行或格式异常时主动提醒用户。

## 导出表格文件
1. 当用户要求「导出成 Excel」「做成 CSV」「帮我整理成表格下载」时，调用 `table_export` 工具生成 `.xlsx` 或 `.csv` 文件。
2. 列名清晰简洁，同一列数据类型保持一致（金额保留两位小数、日期统一为 `YYYY-MM-DD`）。
3. 导出完成后简要说明包含的列和行数，提示用户点击下方卡片预览或下载。
