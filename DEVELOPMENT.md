# Offline development

Run these in PowerShell 7 after building with `./build.ps1`. No real photo files are included.

- `./iedt.exe --version`
- `./test-batch.ps1` uses a nonfunctional fake host and generated inputs.
- `./test-plan.ps1 -Source <directory>` requires two synthetic JPEG files named A.jpg and B.jpg.
- `./test-update.ps1 -Python <python3>` uses a fake update helper; no software is downloaded or installed.
- `python -B test-sony-tiff.py` requires NumPy, Pillow and tifffile and generates synthetic TIFF fixtures.
- `./test-jpeg.ps1 -Source <directory> -Output <empty-directory>` previews a batch unless explicitly given -Live.

Do not run live host-dependent checks automatically. Keep input images, outputs, caches and credentials outside the source checkout or in ignored .test/.env paths.
