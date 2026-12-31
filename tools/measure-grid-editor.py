# SPDX-License-Identifier: GPL-2.0-only
"""Exercise grid editor construction and resizing in native Companion."""
import argparse
import importlib.util
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]

REFRESH = """
    refresh = function(context, event, touch)
        context.gridSamples = context.gridSamples or {}
        if context.gridPrevious then
            context.gridSamples[#context.gridSamples + 1] = {
                tag = context.gridPrevious, usage = getUsage(),
            }
            context.gridPrevious = nil
        end
        if context.gridDone then return end
        local state = context.editorUi
        local tag = context.gridAction or ("loading:" .. tostring(context.stage))
        if state then
            tag = state.session.copying and "copy"
                or state.buildStage and ("build:" .. state.buildStage)
                or state.renderPending and "render"
                or state.drag and state.drag.pending and "resize-candidates"
                or state.drawerBuild and ("drawer:" .. state.drawerBuild)
                or state.drawerPending and ("command:" .. state.drawerPending.action)
                or state.previewPending and "preview-start"
                or state.previewRefresh and "preview"
                or tag
        end
        print("GRID callback " .. tag)
        local action = context.gridAction
        if action == "resize-start" or action == "resize-slide" then
            local rect = state.controls[state.session.selected].rect
            if action == "resize-slide" then
                local placement = state.session.draft.panels[state.session.selected]
                local width = math.max(1, placement.colSpan - 1)
                local height = math.max(1, placement.rowSpan - 1)
                rect = assert(context.grid.rect(context.zone, {
                    col = placement.col + placement.colSpan - width,
                    row = placement.row + placement.rowSpan - height,
                    colSpan = width, rowSpan = height,
                }, state.session.draft.grid.columns, state.session.draft.grid.rows, 4))
            end
            event = action == "resize-start" and EVT_TOUCH_FIRST or EVT_TOUCH_SLIDE
            touch = { x = rect.x + 2, y = rect.y + 2 }
            context.gridAction = action == "resize-start" and "wait-drag" or "wait-render"
        elseif action == "release" then
            event = EVT_TOUCH_BREAK
            context.gridAction = "wait-release"
        end
        refresh(context, event, touch)
        context.gridPrevious = tag
        assert(#context.errors == 0, table.concat(context.errors, "\\n"))
        if not isFullScreen() or context.stage or context.reloadState then return end
        if not context.gridOpened then
            context.gridOpened = true
            context.aeroMenuHandlers.uiSetup()
            return
        end
        state = context.editorUi
        if not state or state.buildStage or state.drawerBuild
            or state.drawerPending or state.nativeInput or state.renderPending
            or state.previewPending or state.previewRefresh or context.inputQueue
            or state.drag and state.drag.pending then return end
        if not context.gridAction then
            for index, placement in ipairs(state.session.draft.panels) do
                if placement.type == "MEASURE_PANEL" then
                    state.session.selected = index
                    context.gridAction = "resize-start"
                    return
                end
            end
            error("grid measurement panel is missing")
        elseif context.gridAction == "wait-drag" then
            assert(state.drag and state.drag.resize, "resize gesture did not start")
            context.gridAction = "resize-slide"
        elseif context.gridAction == "wait-render" then
            assert(state.session.dirty, "resize did not change the panel")
            context.gridAction = "release"
        elseif context.gridAction == "wait-release" then
            context.gridAction = "settings"
            state.drawerPending = { action = "parent" }
        elseif context.gridAction == "settings" then
            context.gridAction = "close"
            state.drawerPending = { action = "back" }
        elseif context.gridAction == "close" then
            context.gridAction = "done"
        elseif context.gridAction == "done" then
            local file = assert(io.open("/rows.txt", "w"))
            for _, sample in ipairs(context.gridSamples) do
                io.write(file, sample.tag .. " " .. sample.usage .. "\\n")
            end
            io.close(file)
            file = assert(io.open("/capture-ready.txt", "w"))
            io.write(file, "Grid editor construction, resize and settings complete")
            io.close(file)
            context.gridDone = true
        end
    end,
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--companion", type=Path, default=Path("/Applications/EdgeTX Companion 2.12.app"))
    parser.add_argument("--grid", type=int, choices=(4, 6, 8), default=8)
    parser.add_argument("--panel", choices=("output", "model-identity", "rx-battery", "metric"), default="output")
    parser.add_argument("--layout", type=Path, default=ROOT / "src/WIDGETS/AeroGrid/layouts/Default.yaml")
    parser.add_argument("--output", type=Path, default=ROOT / "build/grid-editor-measurement.json")
    args = parser.parse_args()
    spec = importlib.util.spec_from_file_location("measure_model", ROOT / "tools/measure-model-settings.py")
    runner = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(runner)

    def instrument(sd):
        layout = args.layout.read_text()
        layout = re.sub(r"(?m)^(  columns|  rows): \d+$", lambda match: f"{match[1]}: {args.grid}", layout)
        (sd / "WIDGETS/AeroGrid/layouts/Default.yaml").write_text(layout)
        main_path = sd / "WIDGETS/AeroGrid/main.lua"
        source = (ROOT / "src/WIDGETS/AeroGrid/main.lua").read_text()
        needle = "    refresh = refresh,"
        if source.count(needle) != 1:
            raise RuntimeError("Widget entry changed; update grid measurement instrumentation")
        main_path.write_text(source.replace(needle, REFRESH.replace("MEASURE_PANEL", args.panel)))

    text, simulator_hash = runner.measure_native(args.companion, args.output, instrument)
    samples = []
    for line in text.splitlines():
        tag, usage = line.split()
        samples.append({"step": tag, "callback_percent": int(usage),
                        "callback_instructions_below": (int(usage) + 1) * 200})
    report = {"grid": args.grid, "panel": args.panel, "simulator_sha256": simulator_hash, "samples": samples}
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    editor = [sample["callback_percent"] for sample in samples if not sample["step"].startswith("loading:")]
    dashboard = [sample["callback_percent"] for sample in samples if sample["step"].startswith("loading:")]
    print(f"{args.grid}x{args.grid}: {len(samples)} callbacks, editor peak {max(editor)}%, "
          f"dashboard peak {max(dashboard)}%; {args.output}")
    if max(editor) >= 75:
        raise RuntimeError("Grid editor callbacks must stay below 15,000 native instructions")
    # The dashboard scheduler may spend its full 32 x 500 instruction capacity.
    if max(dashboard) > 80:
        raise RuntimeError("Dashboard callbacks exceeded the scheduler's 16,000 instruction capacity")


if __name__ == "__main__":
    main()
