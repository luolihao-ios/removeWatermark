"""向后兼容入口：委托给 iOS 专用脚本 scripts/upload_ios_testflight.py。"""
import upload_ios_testflight

EXPECTED_BUNDLE_ID = upload_ios_testflight.EXPECTED_BUNDLE_ID
EXPECTED_APP_ID = upload_ios_testflight.EXPECTED_APP_ID
read_ipa_metadata = upload_ios_testflight.read_ipa_metadata
file_md5_and_size = upload_ios_testflight.file_md5_and_size
make_jwt = upload_ios_testflight.make_jwt
asc_request = upload_ios_testflight.asc_request
upload_chunk = upload_ios_testflight.upload_chunk
upload_ipa = upload_ios_testflight.upload_ipa
main = upload_ios_testflight.main

if __name__ == '__main__':
    main()
