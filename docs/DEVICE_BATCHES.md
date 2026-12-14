# 设备诊断包：批次冻结与回放

`scripts/device_batches.json` 管理 028–030 和后续 **device-only** 批次；更早的专用发布和 native qualification 不在此合同内。`active: null` 表示当前没有批准的新设备包。工作树的四项开发计划不是 030 已冻结的两项计划，开发作业成功也不是打包凭据。

## Build 67 预登记

2026-12-15　[story-device-095](BUILD67_DEVICE_PENDING.json) 绑定 0.5.5、Build 67 和开发计划的 SHA-256。预登记不含产品提交，不能派发设备构建。开发选测按 57 组、1,307 次登记。分区调整后重新核对计划原始字节和展开清单，保留原始通过及失败证据。上一批登记不作回填。

- 离线核对用 `python -B scripts/check_device_registry.py --pending docs/BUILD67_DEVICE_PENDING.json`。
- 完整核验覆盖清单、历史组来源和各分区环境后才允许冻结。设备构建不重跑开发测试，验包单列。详见[本批记录](BUILD67_LOCAL.md)。

## Build 66 预登记

2026-12-14　本地候选为 [story-device-094](BUILD66_DEVICE_PENDING.json)，版本 0.5.4，Build 66。预登记绑定工程版本与[开发计划](../scripts/development_scope.json)的原始字节。离线复核命令为 `python -B scripts/check_device_registry.py --pending docs/BUILD66_DEVICE_PENDING.json`。该文件只给预检使用，没有产品 SHA，不能派发。修改选测清单后重新计算摘要。完整清单含 52 组、1,289 次。首轮编译修复后，预登记对应 41 组、211 次实跑计划及 11 组、1,078 次待核实的历史结果。画布仅纳入组合编译，未计入本次执行。摘要和候选清单见[本地记录](BUILD66_LOCAL.md)。

七条定位用例只用于检查上轮失败，未计入设备计划。已恢复原 52 组，按第三轮应用执行时间分为三个应用分区，业务保留一组实跑。恢复时的计划 SHA-256 为 `1f1fd5512a7de67352ccf5ace0180664ebf998bf8815711a8e603f50cd1db0a3`。之后把两条冷启动路径所在组调到各自分区首位，预登记更新为 `c6430c95387ef1e88d19de5410cd319ad0e66f90520beb642eff0fe04dba7c3f`。

因三份作业未分配机器，保留独立执行并核验通过的 68 次应用原始来源，调度 28 组 143 次。首轮 11 组业务和 13 组应用仍需依照新构建复核等价性。本轮预登记 SHA-256 为 `7e600bf3399f926d612fc1c1ac767eeac7d9d29be767a85e0cb4930ad8ba1e6a`。

带封面 EPUB 冷开已通过。分开两组宿主的冷启动环境，实跑 14 组 71 次，保留已有的 38 组 1,218 次原始来源待复核。预登记 SHA-256 为 `6676fc95f3f370d1b6fb496205ba3fb4087aad266a9d7f0236eea72921ca5bdb`。

## Build 66 冻结与验包

2026-12-14　[开发验证 49313660507](https://github.com/wan780839395-cyber/YueJing/actions/runs/49313660507)核对完整 52 组 1,289 次后，按上方最终预登记追加 `story-device-094`，保留 Build 65 的 `story-device-093` 及全部 77 条旧登记。产品 `2c82c61e3e84679e9caa946bf79da77b6b768e12`，唯一登记差异提交 `b476926b09721068e06a11d99fa23f60411cb1f6`。[设备构建 49320961881](https://github.com/wan780839395-cyber/YueJing/actions/runs/49320961881)使用该批次，已回放验包并核对原包摘要。[交付登记](CURRENT_STATUS.md#build-66-交付记录)单列实跑、复用、验包与真机待验项。

## 冻结步骤

1. 先审核产品提交 P。其 `project.yml` 必须已有正确版本/构建号；其 `plan_path` 必须已包含本次精确的 `cases`、分支和开发超时预算。计划只写在这一份文件里。对该文件的 Git blob **原始字节**计算 SHA256（不重排 JSON、不转换换行）。
2. 冻结提交 F 以 P 为唯一父提交，只修改 `scripts/device_batches.json`。在 `batches` 追加新的永久批次键，填写 `version`、`build`（字符串）、`product`（P 的完整 SHA）、`plan_sha256`；按需覆盖 `defaults` 中的分支、计划路径、runner、作业和工具准备分钟数。`active` 指向新键，不设 `legacy_source`。修订已冻结的批次时追加新键，不改写旧合同。新批次的 receipt 使用该永久键，而非可移动的 `device-active`。
3. 审核 F 后才可从登记分支显式选择 `device-active`，同名确认，提供 F 的完整 SHA、冻结计划 SHA256，两个 IPA 开关均为 true，前次验证 run 留空。仅首次 attempt 可进入；Linux admission 先校验干净源码、父子关系、版本和计划，输出已审核的主机和时间预算，之后才调度设备作业。设备作业重验合同和实际主机架构；仍只构建 arm64 iPhoneOS 未签名诊断包，不宣称 UI 通过。
4. 使用独立取得的发布 SHA、run ID、IPA SHA256，针对解包后的 **task3-unsigned-ipa** 目录验证。新批次的离线 Git 库须含 F 和 P，才能复核冻结边界；此后切换 active 不影响按永久键回放。

```text
python -B scripts/bookmark_device_package.py verify-batch-download BATCH DIR SOURCE_SHA RUN_ID IPA_SHA256
python -B scripts/check_device_registry.py --artifact-030 EXTRACTED_030_DIR
```

旧的 `verify-download`、`verify-search-download`、`verify-search-return-download` 入口以及旧 receipt、IPA 文件名和证据路径不变。回放按独立摘要、同 run 的设备 gate、Release 全部文件、镜像、未签名状态和许可证校验，不从当前开发计划重新构造历史产物。第二条命令还需本地 Git 历史中的 030 产品及发布对象；负例只篡改临时副本，不修改原包。
