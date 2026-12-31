import sqlite3
import unittest

class NativeHistory(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
        CREATE TABLE chat(guid);
        CREATE TABLE handle(id);
        CREATE TABLE chat_handle_join(chat_id,handle_id);
        CREATE TABLE chat_message_join(chat_id,message_id,message_date);
        CREATE TABLE message(guid,text,attributedBody,is_from_me,date,date_read,is_delivered,error,
          associated_message_type,associated_message_guid,associated_message_emoji,thread_originator_guid,
          date_edited,date_retracted,cache_has_attachments,is_system_message,item_type,is_sent);
        INSERT INTO chat VALUES('any;-;+10000000001'),('any;-;+10000000002');
        INSERT INTO handle VALUES('+10000000001'),('+10000000002');
        INSERT INTO chat_handle_join VALUES(1,1),(2,2);
        INSERT INTO message VALUES
         ('a',NULL,X'01012b026869',1,100,0,1,0,0,NULL,NULL,NULL,0,0,0,0,0,1),
         ('b','Hi again',NULL,0,200,0,0,0,0,NULL,NULL,'a',10,0,0,0,0,0),
         ('c','private',NULL,0,300,0,0,0,0,NULL,NULL,NULL,0,0,0,0,0,0),
         ('d','reacted',NULL,0,400,0,0,0,2006,'p:0/a','👋',NULL,0,0,0,0,0,0);
        INSERT INTO chat_message_join VALUES(1,1,100),(1,2,200),(2,3,300),(1,4,400);
        """)

    def history(self):
        from native_messages import history
        return history(self.db,'any;-;+10000000001')

    def test_live_snapshot_includes_hidden_reactions_and_receipts(self):
        self.db.execute("UPDATE message SET date_read=800000000000000123 WHERE rowid=1")
        snapshot = self.history()["nativeSnapshot"]
        self.assertEqual(snapshot, [
            4,0,0,0,0,0,0,400,0,0,2006,0,
            2,0,0,0,10,0,0,200,0,0,0,0,
            1,800000000000000123,1,0,0,0,1,100,0,0,0,0])
        from native_messages import history
        self.assertIsNone(history(self.db,'any;-;+10000000001',before=2).get("nativeSnapshot"))

    def test_deferred_photo_and_missing_join(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            UPDATE message SET cache_has_attachments=1,text=NULL WHERE rowid=2;
        """)
        with TemporaryDirectory(dir=".build") as folder, patch.object(Path,"home",return_value=Path(folder).resolve()):
            photo = Path.home() / "Library/Messages/Attachments/aa/sample.jpg"
            photo.parent.mkdir(parents=True)
            pending = self.history()
            self.assertEqual(pending["mediaWatch"][0]["message"],2)
            self.assertEqual(pending["mediaWatch"][0]["records"],[])
            self.db.execute("INSERT INTO attachment VALUES(?, 'image/jpeg',0,1,3)",(str(photo),))
            self.db.execute("INSERT INTO message_attachment_join VALUES(2,1)")
            pending = self.history()
            self.assertEqual(pending["turns"][-1]["images"],[None])
            self.assertEqual(pending["mediaWatch"][0]["pending"],{str(photo):3})
            photo.write_bytes(b"a")
            self.assertEqual(self.history()["turns"][-1]["images"],[None])
            photo.write_bytes(b"abc")
            loaded = self.history()
            self.assertEqual(loaded["turns"][-1]["images"],[str(photo)])
            self.assertEqual(loaded["mediaWatch"][0]["pending"],{})
            self.assertEqual(loaded["turns"][-1]["native"]["parts"][0]["attachmentID"],1)
            self.assertEqual(loaded["turns"][-1]["native"]["revision"],10)
            identity = loaded["turns"][-1]["native"]["parts"][0]["asset"]
            stat = photo.stat()
            self.assertEqual(identity,dict(url=photo.as_uri(),inode=stat.st_ino,size=3,
                seconds=stat.st_mtime_ns//10**9,nanos=stat.st_mtime_ns%10**9))
            photo.unlink()
            photo.symlink_to(Path(folder).resolve()/"outside.png")
            photo.resolve().write_bytes(b"private")
            outside = self.history()["turns"][-1]
            self.assertEqual(outside["images"],[None])
            self.assertNotIn("asset",outside["native"]["parts"][0])
            self.assertNotIn("outside.png",str(outside))
            self.db.execute("UPDATE attachment SET filename='/outside/private.jpg'")
            self.assertEqual(self.history()["mediaWatch"][0]["pending"],{})
            self.db.execute("UPDATE message SET date_retracted=1 WHERE rowid=2")
            self.assertEqual(self.history()["mediaWatch"],[])

    def test_staged_files_match_outgoing_transport_only(self):
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes,transfer_name);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            UPDATE message SET cache_has_attachments=1 WHERE rowid IN (1,2);
            INSERT INTO attachment VALUES(NULL,'image/jpeg',0,1,11,'Attachment-2.jpg'),
              ('/fixture/Attachment-1.pdf','application/pdf',0,1,19,NULL),
              (NULL,'image/jpeg',0,1,11,'personal.jpg');
            INSERT INTO message_attachment_join VALUES(1,1),(1,2),(1,3),(2,1);
        """)
        outgoing,incoming = self.history()["turns"]
        self.assertEqual(outgoing["native"]["staged"],[
            dict(number=2,kind="jpg",size=11),dict(number=1,kind="pdf",size=19)])
        self.assertNotIn("staged", incoming["native"])
        self.db.execute("UPDATE message SET date_retracted=101 WHERE rowid=1")
        self.assertNotIn("staged",self.history()["turns"][0]["native"])

    def test_media_tapbacks_follow_parts_and_removals(self):
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            UPDATE message SET cache_has_attachments=1,text='\ufffc\ufffc\ufffcCaption' WHERE rowid=1;
            INSERT INTO attachment VALUES(NULL,'image/jpeg',0,1,3),(NULL,'application/pdf',0,1,4),
                (NULL,'image/png',0,1,5);
            INSERT INTO message_attachment_join VALUES(1,1),(1,2),(1,3);
            INSERT INTO message(guid,is_from_me,date,associated_message_type,associated_message_guid,is_system_message,item_type)
                VALUES('e',1,500,2001,'p:1/a',0,0),('f',0,600,2002,'p:2/a',0,0),
                      ('g',0,700,2003,'p:3/a',0,0),('h',0,800,3002,'p:2/a',0,0);
            INSERT INTO chat_message_join VALUES(1,5,500),(1,6,600),(1,7,700),(1,8,800);
        """)
        native=self.history()["turns"][0]["native"]
        self.assertEqual(native["badges"],"😂")
        self.assertIsNone(native["myTapback"])
        self.assertEqual(native["reactionRevision"],5)
        self.assertEqual(native["parts"],[dict(photo=0,badges="👋"),dict(file=0,badges="👍",myTapback="👍"),
                                          dict(photo=1,badges="")])
        self.db.execute("UPDATE message SET text='caption' WHERE rowid=1")
        ambiguous=self.history()["turns"][0]["native"]
        self.assertEqual(ambiguous["groupBadges"],"👋👍😂")
        self.assertFalse(any(p["badges"] for p in ambiguous["parts"]))
        self.db.execute("UPDATE message SET date_retracted=899 WHERE rowid=1")
        retracted=self.history()["turns"][0]["native"]
        self.assertEqual((retracted["badges"],retracted["parts"],retracted["groupBadges"]),("",[],""))

    def test_uncaptioned_photo_reaction(self):
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            UPDATE message SET cache_has_attachments=1,attributedBody=NULL WHERE rowid=1;
            INSERT INTO attachment VALUES(NULL,'image/jpeg',0,1,3);
            INSERT INTO message_attachment_join VALUES(1,1);
        """)
        native=self.history()["turns"][0]["native"]
        self.assertEqual(native["parts"],[dict(photo=0,badges="👋")])
        self.assertEqual(native["badges"],"")

    @staticmethod
    def archive(text, bold):
        """A synthetic archive in the layout Messages writes: one plain run, then one bold run."""
        raw = text.encode()
        return (b"\x04\x0bstreamtyped\x81\xe8\x03\x84\x01@\x84\x84\x84\x12NSAttributedString\x00"
            b"\x84\x84\x08NSObject\x00\x85\x92\x84\x84\x84\x08NSString\x01\x94\x84\x01+" + bytes([len(raw)]) + raw +
            b"\x86\x84\x02iI\x01" + bytes([len(text)-bold]) + b"\x92\x84\x84\x84\x0cNSDictionary\x00\x94\x84\x01i\x02"
            b"\x92\x84\x96\x96&__kIMBaseWritingDirectionAttributeName\x86\x92\x84\x84\x84\x08NSNumber\x00\x84\x84\x07NSValue\x00\x94"
            b"\x84\x01*\x84\x84\x01q\x9d\xff\x86\x92\x84\x96\x96\x1d__kIMMessagePartAttributeName\x86\x92\x84\x9b\x9c\x9d\x9d\x00\x86\x86"
            b"\x97\x02" + bytes([bold]) + b"\x92\x84\x98\x99\x03\x92\x99\x92\x9a\x92\x9e\x92\x9f\x92\x84\x96\x96\x1a__kIMTextBoldAttributeName"
            b"\x86\x92\x84\x9b\x9c\x84\x99\x99\x01\x86\x86\x86")

    def test_bold_ranges_and_damaged_archives(self):
        from native_messages import text_styles
        blob = self.archive("Meet at seven",5)
        self.assertEqual(text_styles(blob,"Meet at seven"),[[8,5,1]])
        self.assertEqual(text_styles(blob,"Other text"),[])
        for end in range(len(blob)):
            self.assertEqual(text_styles(blob[:end],"Meet at seven"),[])
        for index in range(len(blob)):
            text_styles(blob[:index]+bytes([blob[index]^0xff])+blob[index+1:],"Meet at seven")
        self.db.execute("UPDATE message SET attributedBody=? WHERE rowid=1",(blob,))
        self.assertEqual(self.history()["turns"][0]["native"]["styles"],[[8,5,1]])
        self.db.execute("UPDATE message SET date_retracted=9 WHERE rowid=1")
        self.assertNotIn("styles",self.history()["turns"][0]["native"])

    def test_text_before_attachments_keeps_its_place(self):
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes,user_info);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            UPDATE message SET cache_has_attachments=1,text='First\n\ufffc\nThen 👋\ufffc' WHERE rowid=1;
            INSERT INTO attachment VALUES(NULL,'image/jpeg',0,1,3,NULL),(NULL,'audio/x-m4a',0,1,4,NULL);
            INSERT INTO message_attachment_join VALUES(1,1),(1,2);
        """)
        import plistlib
        self.db.execute("UPDATE attachment SET user_info=? WHERE rowid=2",
                        (plistlib.dumps({"audio-transcription":" On my way "}),))
        native = self.history()["turns"][0]["native"]
        self.assertEqual(native["layout"],[dict(text="First",styles=[],badges="👋"),dict(part=0),
                                           dict(text="Then 👋",styles=[],badges=""),dict(part=1)])
        self.assertEqual(native["files"][0]["transcript"],"On my way")
        self.db.execute("UPDATE message SET text='\ufffc\ufffcCaption' WHERE rowid=1")
        self.assertNotIn("layout",self.history()["turns"][0]["native"])
        self.db.execute("UPDATE message SET text='One\ufffcTwo' WHERE rowid=1")
        self.assertNotIn("layout",self.history()["turns"][0]["native"])

    def test_link_preview_uses_saved_labels_and_local_images(self):
        import plistlib
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        uid = plistlib.UID
        def payload(index=1,placeholder=False):
            return plistlib.dumps({"$top":{"root":uid(1)},"$objects":["$null",
                {"richLinkIsPlaceholder":placeholder,"richLinkMetadata":uid(2)},
                {"title":uid(3),"siteName":uid(0),"image":uid(4),"icon":uid(5)},"River  paths",
                {"richLinkImageAttachmentSubstituteIndex":index},{"richLinkImageAttachmentSubstituteIndex":0}]},
                fmt=plistlib.FMT_BINARY)
        self.db.executescript("""
            ALTER TABLE message ADD COLUMN balloon_bundle_id;
            ALTER TABLE message ADD COLUMN payload_data;
            ALTER TABLE message ADD COLUMN expressive_send_style_id;
            ALTER TABLE message ADD COLUMN service;
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            UPDATE message SET text='https://example.com/river',cache_has_attachments=1,service='SMS',
                expressive_send_style_id='com.apple.MobileSMS.expressivesend.impact',
                balloon_bundle_id='com.apple.messages.URLBalloonProvider' WHERE rowid=2;
        """)
        before = self.history()["nativeSnapshot"]
        with TemporaryDirectory(dir=".build") as folder, patch.object(Path,"home",return_value=Path(folder).resolve()):
            image = Path.home()/"Library/Messages/Attachments/a/image.pluginPayloadAttachment"
            image.parent.mkdir(parents=True)
            image.write_bytes(b"abc")
            self.db.execute("INSERT INTO attachment VALUES('/outside/icon.png',NULL,1,5,9),(?,NULL,1,5,9)",(str(image),))
            self.db.execute("INSERT INTO message_attachment_join VALUES(2,1),(2,2)")
            self.db.execute("UPDATE message SET payload_data=? WHERE rowid=2",(payload(),))
            result = self.history()
            native = result["turns"][-1]["native"]
            self.assertEqual((native["link"]["title"],native["link"]["site"]),("River paths",""))
            self.assertEqual(native["link"]["image"]["url"],image.as_uri())
            self.assertIsNone(native["link"]["icon"])
            self.assertEqual((native["files"],native["effect"],native["service"]),([],"Slam","SMS"))
            self.assertNotEqual(result["nativeSnapshot"],before)
            for bad in (payload(9),):
                self.db.execute("UPDATE message SET payload_data=? WHERE rowid=2",(bad,))
                self.assertIsNone(self.history()["turns"][-1]["native"]["link"]["image"])
            for bad in (payload(placeholder=True),b"bplist00broken",b"x"):
                self.db.execute("UPDATE message SET payload_data=? WHERE rowid=2",(bad,))
                self.assertNotIn("link",self.history()["turns"][-1]["native"])

    def test_stickers_follow_their_part(self):
        import plistlib
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes,sticker_user_info);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            INSERT INTO message(guid,is_from_me,date,associated_message_type,associated_message_guid,is_system_message,item_type,
                cache_has_attachments) VALUES('s',0,500,1000,'p:0/a',0,0,1),('t',0,600,2007,'p:0/a',0,0,1);
            INSERT INTO chat_message_join VALUES(1,5,500),(1,6,600);
        """)
        with TemporaryDirectory(dir=".build") as folder, patch.object(Path,"home",return_value=Path(folder).resolve()):
            image = Path.home()/"Library/Messages/Attachments/a/s.png"
            image.parent.mkdir(parents=True)
            image.write_bytes(b"abc")
            good = plistlib.dumps(dict(sxs="0.25",sys="1.2",ssa="0.45",sro="0.1"))
            self.db.execute("INSERT INTO attachment VALUES(?,'image/png',0,5,3,?),(?,'image/png',0,5,3,NULL)",(str(image),good,str(image)))
            self.db.execute("INSERT INTO message_attachment_join VALUES(5,1),(6,2)")
            turns = self.history()["turns"]
            self.assertEqual([t["native"]["id"] for t in turns],[1,2])
            placed = turns[0]["native"]["stickers"]
            self.assertEqual([(s["x"],s["y"],s["scale"],s["part"]) for s in placed],[(0.25,1.2,0.45,None),(1.0,0.0,0.2,None)])
            self.db.execute("UPDATE attachment SET sticker_user_info=? WHERE rowid=1",
                            (plistlib.dumps(dict(sxs="nan",sys="inf",ssa="1",sro="0")),))
            self.db.execute("""INSERT INTO message(guid,is_from_me,date,associated_message_type,associated_message_guid,
                is_system_message,item_type) VALUES('u',0,700,3007,'p:0/a',0,0)""")
            self.db.execute("INSERT INTO chat_message_join VALUES(1,7,700)")
            self.assertEqual([(s["x"],s["y"]) for s in self.history()["turns"][0]["native"]["stickers"]],[(1.0,1.0)])

    def test_browse_shared_items_in_this_chat_only(self):
        from native_messages import search_history
        self.db.executescript("""
            CREATE TABLE attachment(filename,mime_type,hide_attachment,transfer_state,total_bytes);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            INSERT INTO attachment VALUES(NULL,'image/jpeg',0,0,3),(NULL,'application/pdf',0,0,4),(NULL,NULL,0,0,4),
                (NULL,'image/png',1,0,4);
            INSERT INTO message_attachment_join VALUES(1,1),(2,2),(3,1),(1,4);
        """)
        def find(scope,query=""):
            result = search_history(self.db,"any;-;+10000000001",query,0,scope)
            return result and [hit["id"] for hit in result["hits"]]
        self.assertEqual((find("photos"),find("files"),find("links")),([1],[2],[]))
        self.assertEqual(find("photos","nothing"),[])
        self.assertIsNone(find("everything"))
        self.assertIsNone(find(""))
        self.db.execute("UPDATE message SET date_retracted=1 WHERE rowid=1")
        self.assertEqual(find("photos"),[])

    def test_find_private_current_message_text_only(self):
        from native_messages import search_history
        def find(q):
            return search_history(self.db,"any;-;+10000000001",q)["hits"]
        self.assertEqual([x["id"] for x in find("HI")],[2,1])
        self.assertEqual([x["revision"] for x in find("HI")],[10,0])
        self.assertEqual(find("private"),[])
        self.assertEqual(find("reacted"),[])
        self.assertEqual(find("%"),[])
        self.db.execute("UPDATE message SET date_retracted=8 WHERE rowid=1")
        self.assertEqual([x["id"] for x in find("hi")],[2])
        self.db.execute("INSERT INTO chat_handle_join VALUES(1,2)")
        self.assertIsNone(search_history(self.db,"any;-;+10000000001","hi"))

    def test_find_older_page_and_pagination(self):
        from native_messages import search_history,history
        guid="any;-;+10000000001"
        for n in range(5,260):
            self.db.execute("INSERT INTO message(guid,text,date,is_system_message,item_type) VALUES(?,?,?,0,0)",
                            (str(n),"Straße "+str(n),n*100))
            self.db.execute("INSERT INTO chat_message_join VALUES(1,?,?)",(n,n*100))
        cursor=0
        found=[]
        while True:
            page=search_history(self.db,guid,"STRASSE",cursor)
            found.extend(row["id"] for row in page["hits"])
            if not page["more"]:
                break
            cursor=page["hits"][-1]["id"]
        self.assertEqual(found,list(range(259,4,-1)))
        result=search_history(self.db,guid,"Hi again")["hits"][0]
        self.assertGreater(result["before"],0)
        self.assertIn(2,[r["native"]["id"] for r in history(self.db,guid,before=result["before"])["turns"]])
        self.assertIsNone(search_history(self.db,guid,"hi",3))

    def test_forward_from_old_search_survives_new_arrivals(self):
        from native_messages import history
        guid = "any;-;+10000000001"
        def add(n):
            self.db.execute("INSERT INTO message(guid,text,date,item_type,is_system_message) VALUES(?,?,?,0,0)",
                            (str(n),str(n),n//3))
            self.db.execute("INSERT INTO chat_message_join VALUES(1,?,?)",(n,1000+n//3))
        for n in range(5,46):
            add(n)
        boundary = 11
        seen = []
        for i in range(10):
            add(46+i)
            result = history(self.db,guid,7,newer=boundary)
            ids = [row["native"]["id"] for row in result["turns"]]
            self.assertIn(result["resumeRow"],ids)
            seen.extend(ids[ids.index(result["resumeRow"]):])
            boundary = result["pageBoundary"]
            if not boundary:
                break
        self.assertFalse(boundary)
        self.assertEqual(seen,list(range(11,47+i)))
        self.assertIsNone(history(self.db,guid,7,newer=3))
        self.assertIsNone(history(self.db,guid,7,before=9,newer=11))
        self.assertIsNone(history(self.db,guid,7,newer=99999))

    def test_reaction_only_windows_do_not_hide_the_conversation(self):
        from native_messages import history
        guid = "any;-;+10000000001"
        for n in range(5,17):
            self.db.execute("""INSERT INTO message(guid,date,item_type,is_system_message,associated_message_type,
                associated_message_guid,is_from_me) VALUES(?,?,0,0,2001,'p:0/b',0)""",(str(n),n*100))
            self.db.execute("INSERT INTO chat_message_join VALUES(1,?,?)",(n,n*100))
        live = history(self.db,guid,3)
        self.assertEqual([t["native"]["id"] for t in live["turns"]],[1,2])
        self.assertEqual(live["nativeSnapshot"][::12],[16,15,14])
        self.assertEqual(live["lastRow"],16)
        self.assertEqual(live["turns"][-1]["native"]["badges"],"👍")
        self.assertEqual(history(self.db,guid,3,before=16)["turns"],live["turns"])
        self.assertEqual(history(self.db,guid,3,newer=5)["turns"],live["turns"])

    def test_hold_reading_position_during_incoming_burst(self):
        from native_messages import history
        guid = "any;-;+10000000001"
        initial = history(self.db,guid,3)
        self.db.execute("UPDATE message SET date_read=123 WHERE rowid=1")
        self.assertEqual(history(self.db,guid,3,hold=4)["pageBoundary"],0)
        self.db.execute("INSERT INTO message(guid,is_from_me,text,date,item_type,is_system_message) VALUES('other',0,'Other',405,0,0)")
        self.db.execute("INSERT INTO chat_message_join VALUES(2,5,405)")
        for n in range(6,256):
            self.db.execute("INSERT INTO message(guid,is_from_me,text,date,item_type,is_system_message) VALUES(?,?,?,?,0,0)",
                            (str(n),0,str(n),n*100))
            self.db.execute("INSERT INTO chat_message_join VALUES(1,?,?)",(n,n*100))
        held = history(self.db,guid,3,hold=initial["lastRow"])
        self.assertEqual(held["pageBoundary"],6)
        self.assertEqual([row["native"]["id"] for row in held["turns"]],[1,2])
        self.assertEqual(held["turns"][0]["native"]["delivery"],"Read")
        self.assertEqual(history(self.db,guid,3,newer=6)["resumeRow"],6)
        self.assertIsNone(history(self.db,guid,3,before=6,hold=4))

    def test_read_only_identity_and_status(self):
        self.db.execute('pragma query_only=on')
        rows = self.history()['turns']
        self.assertEqual(len(rows),2)
        self.assertEqual(rows[0]['question'],'hi')
        self.assertEqual(rows[0]['native']['delivery'],'Delivered')
        self.assertEqual(rows[0]['native']['badges'],'👋')
        self.assertEqual(rows[1]['native']['reply'],'hi')
        self.assertEqual(rows[1]['native']['replyRow'],1)
        self.assertTrue(rows[1]['native']['edited'])

    def test_tapback_ownership_survives_replacement_and_removal(self):
        def status():
            native = self.history()["turns"][0]["native"]
            return native["badges"], native.get("myTapback"), native.get("reactionRevision")
        def react(n, kind, glyph=None, mine=1):
            self.db.execute("""INSERT INTO message(guid,is_from_me,date,associated_message_type,
                associated_message_guid,associated_message_emoji,is_system_message,item_type)
                VALUES(?,?,?,?, 'p:0/a',?,0,0)""", (str(n), mine, n*100, kind, glyph))
            self.db.execute("INSERT INTO chat_message_join VALUES(1,?,?)", (n,n*100))
        self.assertEqual(status(), ("👋", None, 0))
        react(5,2006,"👋")
        self.assertEqual(status(), ("👋👋","👋",5))
        react(6,2000)
        self.assertEqual(status(), ("👋❤️","❤️",6))
        react(7,3006,"👋")
        self.assertEqual(status(), ("👋❤️","❤️",7))
        react(8,3000)
        self.assertEqual(status(), ("👋",None,8))
        react(9,3006,"👋",mine=0)
        self.assertEqual(status(), ("",None,8))

    def test_read_and_removal(self):
        self.db.execute('UPDATE message SET date_read=500 WHERE guid="a"')
        self.db.execute('UPDATE message SET associated_message_type=3006 WHERE guid="d"')
        row = self.history()['turns'][0]
        self.assertEqual(row['native']['delivery'],'Read')
        self.assertEqual(row['native']['badges'],'')

    def test_group_refused(self):
        self.db.execute('INSERT INTO chat_handle_join VALUES (1,2)')
        self.assertIsNone(self.history())

    def test_retraction_and_failure(self):
        self.db.execute("UPDATE message SET date_retracted=800 WHERE guid='b'")
        self.db.execute("UPDATE message SET error=25 WHERE guid='a'")
        rows = self.history()['turns']
        self.assertEqual(rows[0]['native']['delivery'],'Not delivered')
        self.assertNotIn('Hi again',str(rows))

    def test_page_boundary_is_chat_scoped_and_stable_under_new_arrivals(self):
        from native_messages import history
        guid = 'any;-;+10000000001'
        self.db.execute('UPDATE chat_message_join SET message_date=100 WHERE message_id=2')
        first = history(self.db,guid,2)
        self.assertTrue(first['more'])
        self.assertEqual(first['cursor'],2)
        self.db.execute("INSERT INTO message VALUES('new','later',NULL,0,700,0,0,0,0,NULL,NULL,NULL,0,0,0,0,0,0)")
        self.db.execute('INSERT INTO chat_message_join VALUES(1,5,700)')
        earlier = history(self.db,guid,2,first['cursor'])
        self.assertEqual([r['question'] for r in earlier['turns']],['hi'])
        self.assertFalse(earlier['more'])
        self.assertIsNone(history(self.db,guid,2,3))

    def test_reply_and_tapback_cross_pages(self):
        from native_messages import history
        guid = 'any;-;+10000000001'
        recent = history(self.db,guid,2)
        self.assertEqual(recent['historyWatch']['rows'][::8],[1])
        self.assertEqual(recent['turns'][0]['native']['reply'],'hi')
        self.assertEqual(recent['turns'][0]['native']['replyRow'],1)
        previous = history(self.db,guid,2,recent['cursor'])
        self.assertEqual(previous['turns'][0]['native']['badges'],'👋')
        self.assertEqual(previous['turns'][0]['native']['replies'],1)
        self.db.execute("UPDATE message SET associated_message_type=3006 WHERE guid='d'")
        self.assertEqual(history(self.db,guid,2,recent['cursor'])['turns'][0]['native']['badges'],'')

    def test_thread_shows_root_and_replies_only(self):
        from native_messages import history
        guid = 'any;-;+10000000001'
        self.db.execute("UPDATE message SET thread_originator_guid='a' WHERE guid='c'")
        self.db.execute("INSERT INTO message VALUES ('e','second',NULL,1,500,0,1,0,0,NULL,NULL,'a',0,0,0,0,0,1)")
        self.db.execute('INSERT INTO chat_message_join VALUES (1,5,500)')
        for anchor in (1,2,5):
            rows = history(self.db,guid,thread=anchor)['turns']
            self.assertEqual([r['native']['id'] for r in rows],[1,2,5])
            self.assertEqual(rows[0]['native']['replies'],2)
        self.assertIsNone(history(self.db,guid,thread=3))
        self.assertIsNone(history(self.db,guid,thread=4))
        self.db.execute("UPDATE message SET date_retracted=600 WHERE guid='a'")
        self.assertEqual(history(self.db,guid,2)['turns'][-1]['native']['reply'],'Message unsent')
        self.assertNotIn("'hi'",str(history(self.db,guid,thread=2)))

    def test_watch_visible_thread_and_earlier_messages(self):
        from native_messages import history
        guid = "any;-;+10000000001"
        for result, expected in [(history(self.db,guid,thread=2),[1,2]),
                                 (history(self.db,guid,before=2),[1])]:
            watch = result["historyWatch"]
            self.assertEqual(watch["through"],4)
            self.assertEqual(watch["rows"][::8],expected)
            self.assertEqual(watch["rows"][:8],[1,0,0,0,1,0,1,0])
        self.assertIsNone(self.history().get("historyWatch"))

    def test_cross_chat_parent_never_disclosed(self):
        from native_messages import history
        self.db.execute("UPDATE message SET thread_originator_guid='c' WHERE guid='b'")
        self.assertNotIn("private",str(self.history()))
        self.assertIsNone(history(self.db,'any;-;+10000000001',thread=2))

class EditHistory(unittest.TestCase):
    history = NativeHistory.history
    def setUp(self):
        NativeHistory.setUp(self)
        self.db.execute('ALTER TABLE message ADD COLUMN message_summary_info BLOB')
        self.db.execute("UPDATE message SET date=1000000000,date_edited=4000000000 WHERE guid='b'")
        self.set_summary({'ec':{'0':[self.entry("Earlier",1),self.entry("Hi again",4)]}})

    def entry(self,text,stamp):
        return {'t':b'streamtyped\x01+' + bytes([len(text.encode())]) + text.encode(),'d':stamp}

    def set_summary(self,value):
        import plistlib
        self.db.execute("UPDATE message SET message_summary_info=? WHERE guid='b'",
                        (plistlib.dumps(value,fmt=plistlib.FMT_BINARY),))

    def revisions(self):
        from native_messages import revisions
        return revisions(self.db,'any;-;+10000000001',2)

    def test_history_only_on_demand(self):
        page = self.history()
        self.assertNotIn('Earlier',str(page))
        self.assertTrue(page['turns'][1]['native']['edited'])
        self.assertEqual(self.revisions()['versions'],[
            dict(body="Earlier",date=978307201),dict(body="Hi again",date=978307204)])
        self.set_summary({'ec':{'1':[self.entry("Original",1),self.entry("Hi again",4)]}})
        self.assertEqual(self.revisions()['versions'][0]['body'],'Original')

    def test_retracted_parts_never_disclosed(self):
        self.set_summary({'rp':[0],'ec':{'0':[self.entry("hidden",1),self.entry("Hi again",4)]}})
        self.assertIsNone(self.revisions())
        self.assertNotIn('Hi again',str(self.history()))
        self.db.execute("UPDATE message SET text=NULL WHERE guid='b'")
        self.assertEqual(self.history()['turns'][1]['answer'],'Message unsent')

    def test_bad_revision_refused(self):
        from native_messages import revisions
        self.assertIsNone(revisions(self.db,'any;-;+10000000002',2))
        for versions in [[self.entry("Earlier",1),self.entry("different",4)],
                         [self.entry("Earlier",1),self.entry("Hi again",3),self.entry("Hi again",2)],
                         [dict(t=b'not a string',d=1),self.entry("Hi again",4)]]:
            self.set_summary({'ec':{'0':versions}})
            self.assertIsNone(self.revisions())
        self.db.execute("UPDATE message SET message_summary_info=x'ffff' WHERE guid='b'")
        self.assertIsNone(self.revisions())

class ScheduledHistory(unittest.TestCase):
    history = NativeHistory.history

    def setUp(self):
        NativeHistory.setUp(self)
        self.db.executescript("""
            ALTER TABLE message ADD COLUMN schedule_type INTEGER DEFAULT 0;
            ALTER TABLE message ADD COLUMN schedule_state INTEGER DEFAULT 0;
            UPDATE message SET is_sent=0, is_delivered=0, schedule_type=1, schedule_state=1,
              date=4000000000000000000 WHERE guid='a';
        """)

    def test_future_outgoing_is_not_delivered(self):
        native = self.history()['turns'][0]['native']
        self.assertEqual(native['delivery'],'Scheduled')
        self.assertIsNotNone(native['date'])
        self.db.execute("UPDATE message SET is_sent=1,is_delivered=1 WHERE guid='a'")
        self.assertEqual(self.history()['turns'][0]['native']['delivery'],'Delivered')
        self.db.execute("UPDATE message SET error=25 WHERE guid='a'")
        self.assertEqual(self.history()['turns'][0]['native']['delivery'],'Not delivered')

    def test_time_alone_is_not_a_schedule(self):
        self.db.execute("UPDATE message SET schedule_type=0,schedule_state=0")
        self.assertEqual(self.history()['turns'][0]['native']['delivery'],'Sending…')
