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

## Build machine

A separate computer builds the Photo model and the 3D plan for every capture the phones send, so the heavy work does not run on scan.vuuro.com. It reads the build queue with the admin key, downloads each capture, checks its sha256, builds, uploads the model, the plan and the tour photos, and reports done or failed. It works the same on Windows, macOS and Linux.

### What it needs

- Python 3.10 to 3.13
- This folder at the same commit as the Scan Service. To update, get the new commit (`git fetch` and `git checkout <commit>` in the repository, or copy this folder again), then install and test again.
- The admin key of the Scan Service in the environment variable `SCAN_SERVICE_ADMIN_API_KEY`. Keep it in the environment of this computer only, never in a file in the repository.

### Install and test

Windows (PowerShell):

```
py -3 -m venv .venv
.venv\Scripts\python -m pip install -r requirements.txt
.venv\Scripts\python -m unittest test_build_worker test_photo_model test_plan3d
```

macOS and Linux:

```
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python -m unittest test_build_worker test_photo_model test_plan3d
```

### Run it

Windows (PowerShell), with the key set once for your user in System Settings > Environment variables:

```
.venv\Scripts\python build_worker.py --remote --server https://scan.vuuro.com --watch 60
```

macOS and Linux:

```
.venv/bin/python build_worker.py --remote --server https://scan.vuuro.com --watch 60
```

`--watch 60` checks the queue every minute and keeps running after a network error. Without it the worker builds what is waiting and stops. `--session ID` builds only that scan, also after an earlier failed build. `--work` sets the folder for the downloads (default: a `vuuro-build-worker` folder in the system temp folder); it is emptied after each build. Only one worker runs per work folder.

### Keep it running

- Windows: Task Scheduler, a task that starts at log on and runs the Windows command above with "Start in" set to this folder.
- macOS: a LaunchAgent in `~/Library/LaunchAgents` with `ProgramArguments` set to the macOS command above, `WorkingDirectory` set to this folder, the key in `EnvironmentVariables` and `KeepAlive` true.
- Linux: a systemd service with `WorkingDirectory` set to this folder, `ExecStart` set to the Linux command above, the key in an `EnvironmentFile` that only that user can read, and `Restart=always`.

The worker prints every build and the error of a failed one in its own window or log, and the server keeps that error with the capture. A capture is tried at most twice, unless `--session` names it.
