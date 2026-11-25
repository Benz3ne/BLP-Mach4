"""Apply KeyParamDefaults.csv (same folder) to the active design's user
parameters, so the model can be checked against a known, neutral key layout
without running a probe trigger. Parameters missing from the document are
skipped and listed; nothing is created."""

import adsk.core
import adsk.fusion
import csv
import os
import traceback


def run(context):
    ui = None
    try:
        app = adsk.core.Application.get()
        ui = app.userInterface
        design = adsk.fusion.Design.cast(app.activeProduct)
        if not design:
            ui.messageBox("Open the keytop design (Design workspace) first.")
            return

        csv_path = os.path.join(os.path.dirname(os.path.realpath(__file__)), "KeyParamDefaults.csv")
        user_params = design.userParameters
        params, values, missing = [], [], []

        with open(csv_path, newline="") as f:
            for row in csv.DictReader(f):
                p = user_params.itemByName(row["Name"])
                if not p:
                    missing.append(row["Name"])
                    continue
                params.append(p)
                values.append(adsk.core.ValueInput.createByString(f"{row['Value']} {row['Unit']}"))

        if not params:
            ui.messageBox("None of the parameters in KeyParamDefaults.csv exist in this design.")
            return

        if ui.messageBox(f"Apply {len(params)} default key parameters to '{app.activeDocument.name}'?",
                         "Apply Key Defaults", adsk.core.MessageBoxButtonTypes.YesNoButtonType) \
                != adsk.core.DialogResults.DialogYes:
            return

        design.modifyParameters(params, values)

        msg = f"Applied {len(params)} parameters."
        if missing:
            msg += f"\n\n{len(missing)} not found in this design (skipped):\n" + ", ".join(missing[:40])
            if len(missing) > 40:
                msg += ", ..."
        ui.messageBox(msg, "Apply Key Defaults")
    except Exception:
        if ui:
            ui.messageBox("Failed:\n{}".format(traceback.format_exc()))
