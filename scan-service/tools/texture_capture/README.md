# Photo model on a PC

Builds the fuller Photo model from the capture zip that Vuuro Scan exports: the best photo for each triangle, even colour across seams, and the floor and wall holes filled from the room's planes. The phone keeps its own Photo model; this is the heavier version that does not fit in the phone's memory.

## What you need

- Python 3.10 or newer
- `pip install numpy scipy pillow`

## Use it from the page

1. In Vuuro Scan, open the scan and use **Export capture files**. Copy the zip to the PC.
2. Double-click `photo-model.bat` (or run `python photo_model_app.py`). The page opens at http://127.0.0.1:8765.
3. Drop the zip on the page and wait. The first build of a one-floor capture takes about 10 minutes; building the same zip again reuses the unpacked files and the photo scores.
4. The result shows in a 3D view on the page. **Open the folder** gives the `.glb`, next to a `.json` with the numbers.

Files go to `VuuroPhotoModels` in your user folder (change it with `--folder`). The page only answers on this PC.

## Use it from the command line

```
python photo_model.py lidar-20261117-104428-13B7DEE5.zip
```

This writes `<zip name>-photo-model.glb` and `<zip name>-photo-model.json` next to the zip, and unpacks into `<zip name>-pc`. Options: `--out`, `--work`, `--max-frames`, `--no-fill-planes`, `--free-space`, `--colour seams`.

## Checks

The model is checked the same way the Scan Service checks an upload (GLB 2.0, length, JSON chunk, meshes, at most 120 MB) before it is written.

```
python -m unittest test_photo_model test_texture_capture test_plane_fill
```
