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

    def test_cross_chat_parent_never_disclosed(self):
        from native_messages import history
        self.db.execute("UPDATE message SET thread_originator_guid='c' WHERE guid='b'")
        self.assertNotIn("private",str(self.history()))
        self.assertIsNone(history(self.db,'any;-;+10000000001',thread=2))
