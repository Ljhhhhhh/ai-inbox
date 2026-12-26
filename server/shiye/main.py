from . import api, api_ai  # noqa: F401  注册路由
from .mcp_app import route
from .web import app

app.router.routes.append(route)

__all__ = ["app"]
