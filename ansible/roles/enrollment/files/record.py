import os
import sys
import tempfile

with tempfile.NamedTemporaryFile(dir=os.path.dirname(sys.argv[1])) as f:
    f.write(sys.stdin.buffer.read())
    f.flush()
    try:
        os.link(f.name, sys.argv[1])
    except FileExistsError:
        sys.exit("Already enrolled. Refusing to replace " + sys.argv[1])
