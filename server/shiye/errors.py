class ApiError(Exception):
    """可直接返回给客户端的错误。commit=True 时保留事务内已写入的内容（冲突副本）。"""

    def __init__(self, status: int, code: str, message: str, details: dict | None = None, *,
                 retryable: bool = False, commit: bool = False, headers: dict | None = None):
        super().__init__(code)
        self.status, self.code, self.message = status, code, message
        self.details, self.retryable, self.commit, self.headers = details or {}, retryable, commit, headers or {}


def not_found(what: str = "记录") -> ApiError:
    return ApiError(404, "not_found", f"没有找到这条{what}。")


def invalid_state(message: str) -> ApiError:
    return ApiError(409, "invalid_state", message)


def validation(field: str, message: str) -> ApiError:
    return ApiError(422, "validation_error", message, {"fields": [{"field": field, "message": message}]})


def unavailable(capability: str, message: str) -> ApiError:
    return ApiError(503, "capability_unavailable", message, {"capability": capability})
