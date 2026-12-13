# -*- coding: utf-8 -*-
"""C-03 用本地 WebDAV 服务（wsgidav），根目录 tools/davroot，端口 8899，无认证。"""
import os, sys
from wsgidav.wsgidav_app import WsgiDAVApp
from cheroot import wsgi

root = os.path.abspath(os.path.join(os.path.dirname(__file__), "davroot"))
os.makedirs(root, exist_ok=True)
cfg = {"host": "0.0.0.0", "port": 8899, "provider_mapping": {"/": root},
       "simple_dc": {"user_mapping": {"*": True}}, "verbose": 1,
       "dir_browser": {"enable": True}}
app = WsgiDAVApp(cfg)
srv = wsgi.Server((cfg["host"], cfg["port"]), app)
print("wsgidav on 8899 root=%s" % root, flush=True)
srv.start()
