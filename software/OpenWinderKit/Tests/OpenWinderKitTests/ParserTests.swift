import Testing
import Foundation
@testable import OpenWinderKit

@Suite("WinderParser")
struct ParserTests {
    // Built from printRunStatusLine() in the firmware, in the same key order.
    static let statusCalibrated =
        "STATUS state=RUNNING_AUTO turns=1234 remaining=6766 total=8000 rpm_now=500 rpm_target=500 trav_steps=812 trav_mm=10.150 trav_dir=top act_top=1900 act_bot=120 mid_active=0 mid_left=0 chaos_um=-35 chaos_turns_left=9 permit=1 snag=1 top_lim=0 bottom_lim=0 tension_g=42 tension_base_g=40 tension_thresh_g=22 tension_low_turns=0"

    @Test func okAndError() {
        #expect(WinderParser.parse("OK dir=cw") == .ok("dir=cw"))
        #expect(WinderParser.parse("OK") == .ok(""))
        #expect(WinderParser.parse("ERR rpm out of range") == .error("rpm out of range"))
        #expect(WinderParser.parse("ERR") == .error(""))
    }

    @Test func similarWordsAreNotOkOrError() {
        #expect(WinderParser.parse("OKAY then") == .info("OKAY then"))
        #expect(WinderParser.parse("ERRORS: 0") == .info("ERRORS: 0"))
        #expect(WinderParser.parse("") == .info(""))
    }

    @Test func statusLineDecodesEveryField() throws {
        guard case .status(let s) = WinderParser.parse(Self.statusCalibrated) else {
            Issue.record("not a status"); return
        }
        #expect(s.state == .runningAuto)
        #expect(s.turns == 1234)
        #expect(s.remaining == 6766)
        #expect(s.total == 8000)
        #expect(s.rpmNow == 500 && s.rpmTarget == 500)
        #expect(s.travSteps == 812)
        #expect(s.travMm == 10.15)
        #expect(s.travDirection == "top")
        #expect(s.activeTop == 1900 && s.activeBottom == 120)
        #expect(s.chaosMicrons == -35)
        #expect(s.chaosTurnsLeft == 9)
        #expect(s.permitOK && s.snagOK)
        #expect(!s.topLimit && !s.bottomLimit)
        #expect(s.tension == 42 && s.tensionIsCalibrated)
        #expect(s.tensionBaseline == 40 && s.tensionThreshold == 22)
        #expect(abs(s.progress - 1234.0 / 8000.0) < 1e-9)
    }

    @Test func uncalibratedTensionIsFlagged() {
        let line = Self.statusCalibrated.replacingOccurrences(of: "tension_g=42", with: "tension_raw=-1500")
        guard case .status(let s) = WinderParser.parse(line) else { Issue.record("not a status"); return }
        #expect(s.tension == -1500)
        #expect(!s.tensionIsCalibrated)
    }

    @Test func missingOptionalFieldsDefault() {
        guard case .status(let s) = WinderParser.parse("STATUS state=READY turns=0 total=100") else {
            Issue.record("not a status"); return
        }
        #expect(s.state == .ready)
        #expect(s.rpmNow == 0)
        #expect(s.permitOK && s.snagOK)
    }

    @Test func unknownStateIsKept() {
        guard case .status(let s) = WinderParser.parse("STATUS state=BRAND_NEW turns=1 total=2") else {
            Issue.record("not a status"); return
        }
        #expect(s.state == .unknown("BRAND_NEW"))
        #expect(s.state.name == "BRAND_NEW")
    }

    @Test func statusWithoutRequiredFieldsIsInfo() {
        #expect(WinderParser.parse("STATUS rpm_now=5") == .info("STATUS rpm_now=5"))
        #expect(WinderParser.parse("STATUS ") == .info("STATUS "))
    }

    @Test func machineStateRoundTrip() {
        for name in ["IDLE", "CAL_FIND_LIMITS", "CAL_JOG", "READY", "RUNNING_AUTO", "RUNNING_SPIN",
                     "PAUSED_AUTO", "TAP_PAUSE", "FAULT_FAILSAFE", "FAULT_SNAG", "FAULT_TENSION", "TERMINATED"] {
            #expect(MachineState(name: name).name == name)
        }
        #expect(MachineState.faultTension.isFault)
        #expect(MachineState.runningAuto.isMoving)
        #expect(!MachineState.pausedAuto.isMoving)
    }

    @Test func tensionPlotLines() {
        #expect(WinderParser.parse("Min1s_g:-3 Max1s_g:12 Avg3s_g:5")
                == .tensionPlot(TensionPlotSample(min1s: -3, max1s: 12, avg3s: 5, isCalibrated: true)))
        #expect(WinderParser.parse("Min1s_raw:100 Max1s_raw:140 Avg3s_raw:120")
                == .tensionPlot(TensionPlotSample(min1s: 100, max1s: 140, avg3s: 120, isCalibrated: false)))
        #expect(WinderParser.parse("Min1s_g:oops") == .info("Min1s_g:oops"))
    }

    @Test func eventLines() {
        let msg = WinderParser.parse("FAULTSNAP reason=tension_drop state=FAULT_TENSION turns=77 trav_dir=top")
        guard case .event(let name, let fields) = msg else { Issue.record("not an event"); return }
        #expect(name == "FAULTSNAP")
        #expect(fields["reason"] == "tension_drop")
        #expect(fields["turns"] == "77")

        let drift = WinderParser.parse("RECAL_DRIFT correction_bottom_steps=3 correction_top_steps=4 avg_steps=3 avg_mm=0.038 over_turns=2000 at_turn=2000")
        guard case .event(let driftName, let driftFields) = drift else { Issue.record("not an event"); return }
        #expect(driftName == "RECAL_DRIFT")
        #expect(driftFields["over_turns"] == "2000")

        // The suggestion line has no key=value pairs, so it stays plain text.
        #expect(WinderParser.parse("RECAL_DRIFT suggestion: driftcomp 3 2000") == .info("RECAL_DRIFT suggestion: driftcomp 3 2000"))
    }

    @Test func keyValueEdgeCases() {
        #expect(WinderParser.keyValueFields("a=1 b= =3 c a=2") == ["a": "2", "b": ""])
    }
}
