# 客厅版字体与图标

构建 69 使用离线资源。正文、动作和标题用 Noto Sans CJK SC 的 400、500、700 三个真实字重，拉丁字母与数字用同档 Roboto，播放时间轴用等宽数字。图标从 Material Symbols Rounded 取所需字形，光学尺寸 24、字重 450、GRAD 0、描边和填充两种状态。字库以外的在线新字可由系统回退。构建仅读取公开片目、常用字表、界面代码和本地公开素材。禁止上传用户文件名、搜索词或家庭库。

## 生成与验证

1. 安装 Python 的 fonttools。将下表的上游文件按左列名称放在同一输入目录，按 SHA-256 确认精确版本。链接指向上游分支，内容随时间可能变化，升级时另行审核并重新记录散列。
2. 在仓库根目录执行 `python -B tools/living_fonts.py <输入目录>`。脚本重建三档汉字、三档拉丁字母、两组图标和 `tv_icons.dart`。新增图标先更新 `tools/living_symbols.txt`，核对映射与填充状态。
3. `python -B tools/living_fonts.py` 不下载资源，检查中文字映射、字重、等宽数字与每个图标。构建脚本另执行 `python -B tools/living_fonts.py --apk <APK文件>`，逐字节核验八份字体和三份许可。许可保存在 [assets/living](../../../assets/living/) 的 noto-license.txt、roboto-license.txt 和 symbols-license.txt。

本次公开片目共 6282 行、6259 个不同片名，三档中文各有 10,051 个映射。对 U+3400 至 U+9FFF 范围核验，缺字为 0。图标代码提供 115 个常量名称，允许同义常量复用同一字形。

| 文件与上游 | SHA-256 |
| --- | --- |
| [NotoSansCJKsc-Medium.otf](https://raw.githubusercontent.com/notofonts/noto-cjk/main/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Medium.otf) | ca094f6b0001fb048ca39ddd797a0cdb0179e1e55c6561e111c49c3e6a61d7b7 |
| [NotoSansCJKsc-Regular.otf](https://raw.githubusercontent.com/notofonts/noto-cjk/main/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Regular.otf) | 2c76254f6fc379fddfce0a7e84fb5385bb135d3e399294f6eeb6680d0365b74b |
| [NotoSansCJKsc-Bold.otf](https://raw.githubusercontent.com/notofonts/noto-cjk/main/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Bold.otf) | b5f0d1a190a7f9b43c310a8850630af12553df32c4c050543f9059732d9b4c0a |
| [Roboto.ttf](https://raw.githubusercontent.com/google/fonts/main/ofl/roboto/Roboto%5Bwdth,wght%5D.ttf) | d7598e12c5dbef095ff8272cfc55da0250bd07fbdecbac8a530b9b277872a134 |
| [roboto-license.txt](https://raw.githubusercontent.com/google/fonts/main/ofl/roboto/OFL.txt) | 061402327a96aadb0bfb694a960ed289ecd38d383e396243831ab81feb109c41 |
| [symbols-license.txt](https://raw.githubusercontent.com/google/material-design-icons/master/LICENSE) | 58d1e17ffe5109a7ae296caafcadfdbe6a7d176f0bc4ab01e12a689b0499d8bd |
| [symbols.ttf](https://raw.githubusercontent.com/google/material-design-icons/master/variablefont/MaterialSymbolsRounded%5BFILL,GRAD,opsz,wght%5D.ttf) | 7e74e36533ccee12c2b81e75bfcf3ccf123d3bb7e7e46d65d94445f23db0c97c |
| [symbols.codepoints](https://raw.githubusercontent.com/google/material-design-icons/master/variablefont/MaterialSymbolsRounded%5BFILL,GRAD,opsz,wght%5D.codepoints) | a7404d9e5a1b63f496cf05ace45d386075886b5a7f123fba9f29527cb6006fde |
