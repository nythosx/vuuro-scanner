# Photo model on a PC

Builds the fuller Photo model from the capture zip that Vuuro Scan exports: the best photo for each triangle, even colour across seams, and the floor and wall holes filled from the room's planes. The phone keeps its own Photo model; this is the heavier version that does not fit in the phone's memory.

## What you need

- Python 3.10 or newer
- `pip install numpy scipy pillow`

## Use it from the page

1. In Vuuro Scan, open the scan and use **Export capture files**. Copy the zip to the PC.
2. On Windows double-click `photo-model.bat`. On macOS or Linux run `python3 photo_model_app.py` in this folder (`pip3 install numpy scipy pillow` first). The page opens at http://127.0.0.1:8765.
3. Drop the zip on the page and wait. The first build of a one-floor capture takes about 10 minutes; building the same zip again reuses the unpacked files and the photo scores.
4. The result shows in a 3D view on the page. **Open the folder** gives the `.glb`, next to a `.json` with the numbers.

Files go to `VuuroPhotoModels` in your user folder (change it with `--folder`). The page only answers on this PC.

## Use it from the command line

```
python photo_model.py lidar-20261117-104428-13B7DEE5.zip
```

This writes `<zip name>-photo-model.glb` and `<zip name>-photo-model.json` next to the zip, and unpacks into `<zip name>-pc`. Options: `--out`, `--work`, `--max-frames`, `--no-fill-planes`, `--free-space`, `--colour seams`, `--structure-planes` (draw the walls from the clean RoomPlan planes and leave out the scanned wall triangles that lie on them).

## Checks

The model is checked the same way the Scan Service checks an upload (GLB 2.0, length, JSON chunk, meshes, at most 120 MB) before it is written.

```
python -m unittest test_photo_model test_texture_capture test_plane_fill test_plan3d
```

## 3D plan

Builds the schematic dollhouse (the 3D plan layer) from the same capture zip: even walls with the door and window openings cut in, simple furniture built from a few boxes per category, and a wood-plank floor with a baked soft shadow. Python 3.10 or newer with numpy, scipy and pillow, on Windows, macOS or Linux.

```
python plan3d.py lidar-20261117-104428-13B7DEE5.zip
```

This writes `<zip name>-3d-plan.glb` (a few hundred KB) and a `.json` with the numbers next to the zip. Options: `--out`, `--work`, `--no-mesh`, and `--upload URL --session ID --token TOKEN` (or the `VUURO_SCAN_TOKEN` environment variable) to send the plan to the Scan Service, so the web tour shows a **3D plan** button next to **3D scan**. The scan's 3D model must already be uploaded from the phone. Without the mesh the wall height is 2.6 m and stairs always climb the same way.

Walls follow the floor polygon of the capture, so every capture has them. Furniture sizes come from the RoomPlan boxes. The glb uses the same world frame as the Photo model. Light it in the viewer with a hemisphere light and one directional light, without shadow casting; the floor shadow is baked into the floor texture.
