"""跨平台 Swift 语法检查，不等同于 Xcode SDK 编译。"""
from pathlib import Path
import sys
from tree_sitter import Language, Parser
import tree_sitter_swift

root = Path(__file__).resolve().parents[1]
parser = Parser(Language(tree_sitter_swift.language()))
failures = []
files = sorted((root / 'ios').rglob('*.swift'))
for path in files:
    data = path.read_bytes()
    tree = parser.parse(data)
    if tree.root_node.has_error:
        stack = [tree.root_node]
        while stack:
            node = stack.pop()
            if node.type == 'ERROR' or node.is_missing:
                failures.append(f'{path.relative_to(root)}:{node.start_point.row + 1}: {node.type}')
            stack.extend(reversed(node.children))
if failures:
    print('\n'.join(failures))
    sys.exit(1)
print(f'{len(files)} 个 Swift 文件语法检查通过（未执行 iOS 类型检查）。')
