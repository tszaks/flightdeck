import importlib.util
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path


class TypingBridgeTests(unittest.TestCase):
    def setUp(self):
        publisher = Path("Integrations/flightdeck-typing/photon_typing.py")
        spec = importlib.util.spec_from_file_location("typing_fixture", publisher)
        self.bridge = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.bridge)
        directory = tempfile.TemporaryDirectory(dir=".build")
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        (self.home / "runtime").mkdir()
        self.marker = self.home / "runtime/flightdeck-typing.json"
        self.link = self.home / "link.json"
        self.link.write_text(json.dumps({"home":"+10000000001","chat":"iMessage;-;+10000000002"}))
        self.link.chmod(0o600)
        (self.home / ".env").write_text("PHOTON_HOME_CHANNEL=+10000000001\n")
        self.db = sqlite3.connect(self.home / "state.db")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE sessions(source,profile_name,chat_type,chat_id,hidden,archived,end_reason);
            INSERT INTO sessions VALUES('photon','finn','dm','any;-;+10000000001',0,0,NULL);
        """)

    def test_only_current_home_and_no_content(self):
        for chat in ("iMessage;-;+10000000002","any;+;+10000000001","another"):
            self.bridge.publish(self.home,self.link,chat,True,123)
        self.assertFalse(self.marker.exists())
        self.bridge.publish(self.home,self.link,"any;-;+10000000001",True,124)
        self.assertEqual(json.loads(self.marker.read_text()),{"row":1,"active":True,"at":124})
        self.assertEqual(self.marker.stat().st_mode & 0o777,0o600)
        self.bridge.publish(self.home,self.link,"iMessage;-;+10000000001",False,125)
        self.assertEqual(json.loads(self.marker.read_text()),{"row":1,"active":False,"at":125})

    def test_reject_untrusted_link_and_ambiguous_session(self):
        self.link.chmod(0o644)
        self.bridge.publish(self.home,self.link,"any;-;+10000000001",True,123)
        self.assertFalse(self.marker.exists())
        self.link.chmod(0o600)
        self.db.execute("INSERT INTO sessions SELECT * FROM sessions")
        self.db.commit()
        self.bridge.publish(self.home,self.link,"any;-;+10000000001",True,124)
        self.assertFalse(self.marker.exists())

    def test_only_start_and_stop_are_queued(self):
        from unittest.mock import patch
        fake = Path(self.home) / ".hermes/profiles/finn/plugins/flightdeck-typing/photon_typing.py"
        with patch.object(self.bridge._worker, "submit") as submit, patch.object(
                self.bridge, "__file__", str(fake)), patch.object(Path,"home",return_value=self.home):
            for state in ("start","unrelated","stop"):
                self.bridge.accepted_typing(state)
            self.assertEqual([call.args[4] for call in submit.call_args_list], [True,False])
            submit.side_effect = RuntimeError("closed")
            self.bridge.accepted_typing("stop")
        with patch.object(self.bridge._worker,"submit") as submit:
            self.bridge.accepted_typing("start")
            submit.assert_not_called()
