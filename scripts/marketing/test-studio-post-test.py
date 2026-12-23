import copy
import base64, hashlib, io, json, os, tempfile, unittest, zipfile
from datetime import datetime, timezone, timedelta
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import urlencode
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/"ci_scripts"))
import iwatch_studio_post_test as hook
from marketing_r2 import HOST, signed_lease_request
NOW=datetime(2026,12,22,12,0,tzinfo=timezone.utc)
UUIDS=["12345678-1234-4234-9234-"+str(i)*12 for i in range(1,6)]
SHA="a"*40
FIXTURE="b"*64
ENV={"CI_XCODE_CLOUD":"TRUE","CI_XCODEBUILD_ACTION":"test-without-building","CI_XCODEBUILD_EXIT_CODE":"0",
     "CI_START_CONDITION":"manual","CI_BRANCH":"arc/iwatch-native-matrix","CI_XCODE_SCHEME":"iWatch-MarketingCapture","CI_WORKFLOW":"Marketing Matrix iPhone (Private)",
     "IWATCH_MATRIX_PROFILE":"iphone","IWATCH_STUDIO_POST_TEST":"1","CI_BUILD_ID":UUIDS[1],"CI_WORKFLOW_ID":UUIDS[3],
     "CI_PRODUCT_ID":UUIDS[4],"CI_BUILD_NUMBER":"180","CI_COMMIT":SHA,"IWATCH_FIXTURE_SHA256":FIXTURE,
     "CI_TEST_DESTINATION_RUNTIME":"iOS 27.3","CI_TEST_DESTINATION_DEVICE_TYPE":"iPhone 18 Pro","CI_TEST_DESTINATION_UDID":UUIDS[0]}
def lease():
    ident={"schemaVersion":1,"app":"iwatch","requestId":UUIDS[0],"runId":UUIDS[1],"actionId":UUIDS[2],"workflowId":UUIDS[3],"productId":UUIDS[4],
            "sourceCommit":SHA,"role":"iphone","appearance":"both","buildNumber":180,"fixtureSha256":FIXTURE,"macOSBuild":"26C91"}
    path=f"/marketing-fixtures/studio/captures/{UUIDS[0]}/apple-native/{UUIDS[1]}.zip"
    params={"X-Amz-Algorithm":"AWS4-HMAC-SHA256","X-Amz-Content-Sha256":"UNSIGNED-PAYLOAD","X-Amz-Credential":"a"*32+"/20261222/auto/s3/aws4_request",
            "X-Amz-Date":"20261222T120000Z","X-Amz-Expires":"7200","X-Amz-SignedHeaders":"content-type;host;if-none-match","X-Amz-Signature":"c"*64}
    return {"schemaVersion":1,"identity":ident,"objectPath":path,"uploadUrl":f"https://{HOST}{path}?"+urlencode(params),
            "headers":{"Content-Type":"application/zip","If-None-Match":"*"},"expiresAt":(NOW+timedelta(hours=2)).isoformat()}
class PostTest(unittest.TestCase):
    def test_gate_for_exact_successful_test_only_opt_in(self):
        self.assertEqual(hook.profile(ENV),"iphone")
        for k,v in {"IWATCH_STUDIO_POST_TEST":"","CI_XCODEBUILD_ACTION":"archive","CI_XCODEBUILD_EXIT_CODE":"65","CI_BRANCH":"main","CI_XCODE_CLOUD":"FALSE","CI_WORKFLOW":"other","CI_START_CONDITION":"push"}.items():
            self.assertIsNone(hook.profile({**ENV,k:v}))
        with self.assertRaises(ValueError):hook.profile({**ENV,"CI_TEST_DESTINATION_RUNTIME":"iOS 27.2"})
    def test_ipad_proof_is_role_and_workflow_id_specific(self):
        e={**ENV,'IWATCH_STUDIO_POST_TEST':'ipad-proof','IWATCH_MATRIX_PROFILE':'ipad','CI_WORKFLOW':'Marketing Matrix iPad (Private)','CI_WORKFLOW_ID':'3faac9ff-07fb-42c7-a96e-f71f10c27034','CI_PRODUCT_ID':'591B1BB7-A9BA-4254-B950-065D4D7BB10C','CI_TEST_DESTINATION_DEVICE_TYPE':'iPad Pro 13-inch (M5)'}
        self.assertEqual(hook.profile(e),'ipad')
        self.assertIsNone(hook.profile({**ENV,'IWATCH_STUDIO_POST_TEST':'ipad-proof'}))
        self.assertIsNone(hook.profile({**e,'CI_WORKFLOW_ID':UUIDS[3]}))
        self.assertIsNone(hook.profile({**e,'CI_PRODUCT_ID':UUIDS[4]}))
        self.assertIsNone(hook.profile({**e,'CI_WORKFLOW':'Marketing Matrix iPhone (Private)'}))
    def test_exact_ipad_lease_gate_without_new_workflow_setting(self):
        exact={**ENV,'IWATCH_MATRIX_PROFILE':'ipad','CI_WORKFLOW':'Marketing Matrix iPad (Private)','CI_WORKFLOW_ID':'3faac9ff-07fb-42c7-a96e-f71f10c27034','CI_PRODUCT_ID':'591B1BB7-A9BA-4254-B950-065D4D7BB10C','CI_TEST_DESTINATION_DEVICE_TYPE':'iPad Pro 13-inch (M5)'}
        exact.pop('IWATCH_STUDIO_POST_TEST')
        self.assertEqual(hook.profile(exact),'ipad')
        ordinary=dict(ENV);ordinary.pop('IWATCH_STUDIO_POST_TEST')
        self.assertIsNone(hook.profile(ordinary))
        for key,value in {'IWATCH_MATRIX_PROFILE':'iphone','CI_WORKFLOW_ID':UUIDS[3],'CI_PRODUCT_ID':UUIDS[4],'CI_BRANCH':'main','CI_WORKFLOW':'Default','CI_XCODEBUILD_ACTION':'archive','CI_XCODEBUILD_EXIT_CODE':'1','CI_START_CONDITION':'push'}.items():
            e={**exact,key:value}
            with patch('iwatch_studio_post_test.get_lease') as lookup:hook.run(e);lookup.assert_not_called()
        with patch('iwatch_studio_post_test.get_lease',return_value=None) as lookup,patch('iwatch_studio_post_test.export') as export,patch('iwatch_studio_post_test.put_archive') as upload:
            hook.run(exact);lookup.assert_called_once_with(exact['CI_BUILD_ID']);export.assert_not_called();upload.assert_not_called()
        with patch('iwatch_studio_post_test.get_lease',return_value=lease()),patch('iwatch_studio_post_test.export') as export,patch('iwatch_studio_post_test.put_archive') as upload:
            with self.assertRaises(ValueError):hook.run(exact)
            export.assert_not_called();upload.assert_not_called()
    def test_proof_host_build_is_checked_before_native_export(self):
        exact={**ENV,'IWATCH_STUDIO_POST_TEST':'ipad-proof','IWATCH_MATRIX_PROFILE':'ipad','CI_WORKFLOW':'Marketing Matrix iPad (Private)','CI_WORKFLOW_ID':'3faac9ff-07fb-42c7-a96e-f71f10c27034','CI_PRODUCT_ID':'591B1BB7-A9BA-4254-B950-065D4D7BB10C','CI_TEST_DESTINATION_DEVICE_TYPE':'iPad Pro 13-inch (M5)'}
        v=lease();v['identity'].update({'workflowId':exact['CI_WORKFLOW_ID'],'productId':exact['CI_PRODUCT_ID'],'role':'ipad','appearance':'dark','macOSBuild':'26C91'})
        i=hook.validate_lease(v,exact,'ipad',NOW)
        self.assertEqual(i['macOSBuild'],'26C91')
        with patch('iwatch_studio_post_test.subprocess.check_output',return_value='26C91\n') as sw:
            hook.verify_host_build(i);sw.assert_called_once_with(['/usr/bin/sw_vers','-buildVersion'],text=True,timeout=10)
        with patch('iwatch_studio_post_test.get_lease',return_value=v),patch('iwatch_studio_post_test.validate_lease',return_value=i),patch('iwatch_studio_post_test.subprocess.check_output',return_value='26C92\n'),patch('iwatch_studio_post_test.export') as export,patch('iwatch_studio_post_test.put_archive') as upload:
            with self.assertRaises(ValueError):hook.run(exact)
            export.assert_not_called();upload.assert_not_called()
        for bad in ('26C91a','26D5036g',None):
            altered=lease();altered['identity']['macOSBuild']=bad
            with self.assertRaises(ValueError):hook.validate_lease(altered,ENV,'iphone',NOW)
        for bad in ('26C91a','26D5036g',None):
            bad_lease=copy.deepcopy(v);bad_lease['identity']['macOSBuild']=bad
            with self.assertRaises(ValueError):hook.validate_lease(bad_lease,exact,'ipad',NOW)
        with patch('iwatch_studio_post_test.subprocess.check_output') as sw:
            legacy=lease()['identity'];legacy.pop('macOSBuild');hook.verify_host_build(legacy);sw.assert_not_called()
    def test_general_opt_in_all_exact_profiles(self):
        for p in ("iphone","duo-outer","duo-inner","ipad"):
            with self.subTest(profile=p):
                e={**ENV,"IWATCH_MATRIX_PROFILE":p,"CI_WORKFLOW":hook.WORKFLOWS[p],
                   "CI_TEST_DESTINATION_DEVICE_TYPE":hook.PROFILE_RESULTS[p][1]}
                v=lease();v["identity"].update(role=p,appearance="both" if p=="iphone" else "dark")
                self.assertEqual(hook.profile(e),p)
                self.assertEqual(hook.validate_lease(v,e,p,NOW),v["identity"])
                with patch("iwatch_studio_post_test.subprocess.check_output",return_value="26C91\n") as sw:
                    hook.verify_host_build(v["identity"]);sw.assert_called_once_with(["/usr/bin/sw_vers","-buildVersion"],text=True,timeout=10)
                for key in ("macOSBuild","fixtureSha256"):
                    invalid=copy.deepcopy(v);invalid["identity"].pop(key)
                    with self.assertRaises(ValueError):hook.validate_lease(invalid,e,p,NOW)
                for key,bad in (("role","unknown"),("appearance","light"),("workflowId",UUIDS[2]),("productId",UUIDS[2]),("sourceCommit","b"*40),("runId",UUIDS[2]),("fixtureSha256","e"*64)):
                    invalid=copy.deepcopy(v);invalid["identity"][key]=bad
                    with self.assertRaises(ValueError):hook.validate_lease(invalid,e,p,NOW)
                for key,bad in (("IWATCH_MATRIX_PROFILE","unknown"),("IWATCH_STUDIO_POST_TEST","0"),("CI_WORKFLOW","Wrong workflow")):
                    with patch("iwatch_studio_post_test.get_lease") as lookup,patch("iwatch_studio_post_test.export") as export,patch("iwatch_studio_post_test.put_archive") as upload:
                        hook.run({**e,key:bad});lookup.assert_not_called();export.assert_not_called();upload.assert_not_called()
    def test_general_missing_or_mismatched_host_fails_before_export(self):
        for build in (None,"26D5036g","26C92"):
            v=lease()
            if build is None:v["identity"].pop("macOSBuild")
            else:v["identity"]["macOSBuild"]=build
            with patch("iwatch_studio_post_test.get_lease",return_value=v),patch("iwatch_studio_post_test.datetime",wraps=datetime) as dt,patch("iwatch_studio_post_test.subprocess.check_output",return_value="26C91\n"),patch("iwatch_studio_post_test.export") as export,patch("iwatch_studio_post_test.put_archive") as upload:
                dt.now.return_value=NOW
                with self.assertRaises(ValueError):hook.run(ENV)
                export.assert_not_called();upload.assert_not_called()
    def test_legacy_exact_proof_without_opt_in_is_unchanged(self):
        e={**ENV,"IWATCH_MATRIX_PROFILE":"ipad","CI_WORKFLOW":hook.WORKFLOWS["ipad"],"CI_WORKFLOW_ID":"3faac9ff-07fb-42c7-a96e-f71f10c27034","CI_PRODUCT_ID":"591b1bb7-a9ba-4254-b950-065d4d7bb10c","CI_TEST_DESTINATION_DEVICE_TYPE":hook.PROFILE_RESULTS["ipad"][1]}
        e.pop("IWATCH_STUDIO_POST_TEST")
        v=lease();v["identity"].update(role="ipad",appearance="dark",workflowId=e["CI_WORKFLOW_ID"],productId=e["CI_PRODUCT_ID"])
        self.assertEqual(hook.validate_lease(v,e,"ipad",NOW),v["identity"])
        v["identity"].pop("macOSBuild")
        self.assertEqual(hook.validate_lease(v,e,"ipad",NOW),v["identity"])
        with patch("iwatch_studio_post_test.get_lease") as lookup,patch("iwatch_studio_post_test.export") as export:
            hook.run({**e,"CI_PRODUCT_ID":UUIDS[4]});lookup.assert_not_called();export.assert_not_called()
    def test_exact_lease_and_url(self):
        v=lease();self.assertEqual(hook.validate_lease(v,ENV,"iphone",NOW),v["identity"])
        for k in ["runId","workflowId","productId","sourceCommit","role","appearance","buildNumber","fixtureSha256"]:
            v=lease();v["identity"][k]="wrong"
            with self.assertRaises(ValueError):hook.validate_lease(v,ENV,"iphone",NOW)
        for key,value in [("uploadUrl","https://evil.invalid/x"),("objectPath","/wrong"),("headers",{"Content-Type":"application/zip"}),("expiresAt",NOW.isoformat())]:
            v=lease();v[key]=value
            with self.assertRaises(ValueError):hook.validate_lease(v,ENV,"iphone",NOW)
        v=lease();v["uploadUrl"]=v["uploadUrl"].replace("if-none-match","other")
        with self.assertRaises(ValueError):hook.validate_lease(v,ENV,"iphone",NOW)
    def test_receipt_is_canonical_and_only_after_upload(self):
        v=lease();b=b"native";token=hook.receipt(v["identity"],b).split()[1]
        raw=base64.urlsafe_b64decode(token+"="*((-len(token))%4))
        d=json.loads(raw);self.assertEqual(d["archiveSha256"],hashlib.sha256(b).hexdigest());self.assertEqual(d["archiveBytes"],len(b))
        self.assertEqual(raw,json.dumps(d,sort_keys=True,separators=(",",":"),ensure_ascii=False).encode())
        with patch("iwatch_studio_post_test.build_opener") as opener:
            opener.return_value.open.return_value=io.BytesIO(b"")
            hook.put_archive(v,b)
            r=opener.return_value.open.call_args.args[0]
            self.assertEqual(r.get_method(),"PUT");self.assertEqual(r.get_header("If-none-match"),"*")
        with patch("iwatch_studio_post_test.build_opener") as opener:
            opener.return_value.open.side_effect=HTTPError(v["uploadUrl"],412,"conflict",None,None)
            with self.assertRaisesRegex(ValueError,"upload failed") as e:hook.put_archive(v,b)
            self.assertNotIn("X-Amz",str(e.exception))
    def test_no_lease_no_export(self):
        with patch("iwatch_studio_post_test.get_lease",return_value=None),patch("iwatch_studio_post_test.export") as export:
            hook.run(ENV);export.assert_not_called()
    def test_export_archive_and_receipt_only_after_success(self):
        from iwatch_capture_matrix import expected_paths
        from contextlib import redirect_stdout
        from unittest.mock import Mock
        v=lease()
        with tempfile.TemporaryDirectory() as scratch:
            result=Path(scratch)/"test.xcresult";result.mkdir()
            env={**ENV,"CI_RESULT_BUNDLE_PATH":str(result)}
            def fake_export(path,output,sha,origin,p):
                self.assertEqual(path,result);self.assertEqual(sha,SHA);self.assertEqual(origin["runID"],UUIDS[1])
                self.assertEqual(p,"iphone");output.mkdir();files={}
                for name in expected_paths(p):
                    f=output/name;f.parent.mkdir(exist_ok=True);f.write_bytes(name.encode())
                    files[name]={"bytes":len(name),"sha256":hashlib.sha256(name.encode()).hexdigest()}
                (output/"capture.json").write_text(json.dumps({"files":files}))
            sent=[]
            def save(v,data):
                with zipfile.ZipFile(io.BytesIO(data)) as z:
                    self.assertEqual(set(z.namelist()),{"capture.json",*expected_paths("iphone")})
                sent.append(data)
            with patch("iwatch_studio_post_test.get_lease",return_value=v),patch("iwatch_studio_post_test.validate_lease",return_value=v["identity"]),patch("iwatch_studio_post_test.subprocess.check_output",return_value="26C91\n"),patch("iwatch_studio_post_test.export",side_effect=fake_export),patch("iwatch_studio_post_test.put_archive",side_effect=save),redirect_stdout(io.StringIO()) as log:
                hook.run(env)
                self.assertEqual(log.getvalue().strip(),hook.receipt(v["identity"],sent[0]))
            with patch("iwatch_studio_post_test.get_lease",return_value=v),patch("iwatch_studio_post_test.validate_lease",return_value=v["identity"]),patch("iwatch_studio_post_test.subprocess.check_output",return_value="26C91\n"),patch("iwatch_studio_post_test.export",side_effect=fake_export),patch("iwatch_studio_post_test.put_archive",side_effect=ValueError("failure")),redirect_stdout(io.StringIO()) as log:
                with self.assertRaises(ValueError):hook.run(env)
                self.assertEqual(log.getvalue(),"")
    def test_lease_get_uses_exact_uuid_not_arbitrary_path(self):
        r=signed_lease_request(UUIDS[1],"a"*32,"b"*64,NOW)
        self.assertEqual(r.full_url,f"https://{HOST}/marketing-fixtures/studio/leases/{UUIDS[1]}.json")
        self.assertEqual(r.get_method(),"GET")
        with self.assertRaises(ValueError):signed_lease_request("../x","a"*32,"b"*64,NOW)
if __name__=="__main__":unittest.main()
