from pathlib import Path
import sys
import unittest
import struct
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/"ci_scripts"))
from iwatch_landscape_probe import EXPECTED,MAGIC,MODEL,RUNTIME,verify_device,verify_png

class ProbeTests(unittest.TestCase):
    def test_native_landscape_only(self):
        verify_png(MAGIC+struct.pack(">II",*EXPECTED))
        with self.assertRaises(ValueError): verify_png(MAGIC+struct.pack(">II",2064,2752))
        with self.assertRaises(ValueError): verify_png(b"not a png")
    def test_exact_model_runtime_and_id_required(self):
        valid={"devices":{RUNTIME:[{"udid":"single","deviceTypeIdentifier":MODEL}]}}
        verify_device(valid,"single")
        with self.assertRaises(ValueError): verify_device(valid,"other")
        with self.assertRaises(ValueError): verify_device({"devices":{"iOS 27.2":valid["devices"][RUNTIME]}},"single")
        valid["devices"][RUNTIME][0]["deviceTypeIdentifier"]=MODEL.replace("13-inch","11-inch")
        with self.assertRaises(ValueError): verify_device(valid,"single")

if __name__=="__main__": unittest.main()
