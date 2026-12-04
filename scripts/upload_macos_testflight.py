"""macOS 专用：校验 .pkg 安装包并通过 App Store Connect API 上传 macOS TestFlight。"""
import argparse
import gzip
import os
from pathlib import Path
import struct
import sys
import xml.etree.ElementTree as ET
import zlib

import asc_common

EXPECTED_BUNDLE_ID = asc_common.EXPECTED_BUNDLE_ID
EXPECTED_APP_ID = asc_common.EXPECTED_APP_ID
file_md5_and_size = asc_common.file_md5_and_size
make_jwt = asc_common.make_jwt
asc_request = asc_common.asc_request
upload_chunk = asc_common.upload_chunk


def _iter_xar_files(element):
    for child in element.findall('file'):
        yield child
        yield from _iter_xar_files(child)


def _extract_xar_file_bytes(stream, heap_offset, file_elem):
    data_elem = file_elem.find('data')
    if data_elem is None:
        return b''
    offset = int(data_elem.findtext('offset', '0'))
    length = int(data_elem.findtext('length', '0'))
    encoding = data_elem.find('encoding')
    style = encoding.attrib.get('style', '') if encoding is not None else ''
    stream.seek(heap_offset + offset)
    raw = stream.read(length)
    if 'gzip' in style or raw[:2] == b'\x1f\x8b':
        return gzip.decompress(raw)
    return raw


def _parse_bundle_from_xml(xml_bytes):
    root = ET.fromstring(xml_bytes)
    for elem in root.iter():
        tag = elem.tag.split('}')[-1]
        if tag == 'bundle':
            bid = elem.attrib.get('id', '')
            short_v = elem.attrib.get('CFBundleShortVersionString', '').strip()
            build_v = elem.attrib.get('CFBundleVersion', '').strip()
            if bid and short_v and build_v:
                return bid, short_v, build_v
    for elem in root.iter():
        tag = elem.tag.split('}')[-1]
        if tag in ('pkg-info', 'pkg-ref'):
            bid = elem.attrib.get('identifier') or elem.attrib.get('id', '')
            short_v = elem.attrib.get('version', '').strip()
            if bid == EXPECTED_BUNDLE_ID and short_v:
                return bid, short_v, short_v
    return None


def read_pkg_metadata(pkg_path):
    """解析 macOS App Store .pkg (XAR) 内的 Distribution / PackageInfo 并校验 Bundle ID。"""
    pkg_path = Path(pkg_path)
    with pkg_path.open('rb') as stream:
        header = stream.read(28)
        if len(header) < 28:
            raise ValueError('无效的 macOS .pkg 文件：文件头过短')
        magic, header_size, _version, toc_comp_len, _toc_uncomp_len, _cksum = struct.unpack('>4sHHQQI', header)
        if magic != b'xar!':
            raise ValueError('无效的 macOS .pkg 文件：缺少 XAR 文件头（请勿传入 .ipa）')
        stream.seek(header_size)
        toc_bytes = zlib.decompress(stream.read(toc_comp_len))
        heap_offset = header_size + toc_comp_len
        toc_root = ET.fromstring(toc_bytes)
        toc_node = toc_root.find('toc')
        if toc_node is None:
            raise ValueError('macOS .pkg 缺少 TOC 目录')

        candidates = []
        for f_elem in _iter_xar_files(toc_node):
            name = f_elem.findtext('name', '')
            if name in ('Distribution', 'PackageInfo'):
                payload = _extract_xar_file_bytes(stream, heap_offset, f_elem)
                if payload:
                    candidates.append((name, payload))

    if not candidates:
        raise ValueError('macOS .pkg 中未找到 Distribution 或 PackageInfo 元信息')

    parsed = None
    for _name, xml_bytes in candidates:
        parsed = _parse_bundle_from_xml(xml_bytes)
        if parsed and parsed[0] == EXPECTED_BUNDLE_ID:
            break
    if not parsed:
        raise ValueError('macOS .pkg 中未解析到有效的 Bundle ID 与版本信息')

    bundle_id, short_version, build_version = parsed
    if bundle_id != EXPECTED_BUNDLE_ID:
        raise ValueError(f'macOS PKG Bundle ID 不匹配：期望 {EXPECTED_BUNDLE_ID}，实际 {bundle_id}')
    if not short_version or not build_version:
        raise ValueError('macOS PKG 缺少版本号或构建号')
    return bundle_id, short_version, build_version


def check_macos_build_available(build_version, key_id, issuer_id, key_path,
                                short_version='0.1.0', app_id=EXPECTED_APP_ID):
    """在打包前校验 App Store Connect 中 MAC_OS 构建号是否可用。"""
    return asc_common.submit_build_upload(
        artifact_path=None,
        bundle_id=EXPECTED_BUNDLE_ID,
        short_version=short_version,
        build_version=str(build_version),
        platform='MAC_OS',
        uti='com.apple.pkg',
        key_id=key_id,
        issuer_id=issuer_id,
        key_path=key_path,
        app_id=app_id,
        check_only=True,
    )


def upload_pkg(pkg_path, key_id, issuer_id, key_path, app_id=EXPECTED_APP_ID,
               poll_seconds=60, check_only=False):
    bundle_id, short_version, build_version = read_pkg_metadata(pkg_path)
    return asc_common.submit_build_upload(
        artifact_path=pkg_path,
        bundle_id=bundle_id,
        short_version=short_version,
        build_version=build_version,
        platform='MAC_OS',
        uti='com.apple.pkg',
        key_id=key_id,
        issuer_id=issuer_id,
        key_path=key_path,
        app_id=app_id,
        poll_seconds=poll_seconds,
        check_only=check_only,
    )


def main():
    parser = argparse.ArgumentParser(description='macOS 专用：校验 .pkg 并上传 macOS TestFlight')
    parser.add_argument('--pkg', help='已签名 macOS .pkg 文件路径')
    parser.add_argument('--build-version', help='预检时直接指定构建号（无需 .pkg）')
    parser.add_argument('--short-version', default='0.1.0', help='预检时的版本号（默认 0.1.0）')
    parser.add_argument('--key-id', default=os.environ.get('ASC_KEY_ID'), help='App Store Connect API Key ID')
    parser.add_argument('--issuer-id', default=os.environ.get('ASC_ISSUER_ID'), help='App Store Connect Issuer ID')
    parser.add_argument('--key-path', default=os.environ.get('ASC_KEY_PATH'), help='.p8 私钥文件路径')
    parser.add_argument('--poll-seconds', type=int, default=60, help='提交后轮询等待状态秒数')
    parser.add_argument('--check-only', action='store_true', help='仅执行 macOS 上传前检测，不实际上传')
    args = parser.parse_args()

    if not args.key_id or not args.issuer_id or not args.key_path:
        print('请通过参数或环境变量 ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH 提供凭据。', file=sys.stderr)
        sys.exit(2)

    if args.pkg:
        upload_pkg(
            args.pkg,
            args.key_id,
            args.issuer_id,
            args.key_path,
            poll_seconds=args.poll_seconds,
            check_only=args.check_only,
        )
    elif args.check_only and args.build_version:
        check_macos_build_available(
            args.build_version,
            args.key_id,
            args.issuer_id,
            args.key_path,
            short_version=args.short_version,
        )
    else:
        print('请提供 --pkg 路径，或在 --check-only 时提供 --build-version。', file=sys.stderr)
        sys.exit(2)


if __name__ == '__main__':
    main()
