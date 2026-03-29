"""
AWS Lambda entrypoint for API Gateway (REST, HTTP v2) via Mangum.

Environment variables:
  MANGUM_BASE_PATH   Path prefix API Gateway adds before your routes (often the stage),
                     e.g. "/prod" so "/prod/chat" maps to FastAPI "/chat". Default "/" (no strip).

  CORS_ORIGINS       Comma-separated list for the FastAPI app (set in Lambda env for production).

  USE_S3 / S3_BUCKET  Use S3 for chat memory in Lambda; local "../memory" is not writable on Lambda.
"""

import json
import logging
import os

from mangum import Mangum

from server import app

logger = logging.getLogger()
if not logger.handlers:
    logging.basicConfig(level=logging.INFO)

# Lambda must not run ASGI lifespan (no long-lived process)
_base = (os.environ.get("MANGUM_BASE_PATH") or "/").strip() or "/"
if not _base.startswith("/"):
    _base = f"/{_base}"

asgi_handler = Mangum(
    app,
    lifespan="off",
    api_gateway_base_path=_base,
)


def _error_response(status_code: int, message: str) -> dict:
    body = json.dumps({"error": message})
    return {
        "statusCode": status_code,
        "headers": {"content-type": "application/json"},
        "body": body,
        "isBase64Encoded": False,
    }


def handler(event, context):
    """API Gateway / Lambda URL -> ASGI (FastAPI)."""
    try:
        if not isinstance(event, dict):
            return _error_response(500, "Invalid event: expected a JSON object")

        result = asgi_handler(event, context)

        if not isinstance(result, dict) or "statusCode" not in result:
            logger.error("Unexpected adapter response keys: %s", type(result))
            return _error_response(502, "Invalid response from application adapter")

        return result

    except RuntimeError as e:
        err = str(e).lower()
        if "unable to infer" in err or "infer a handler" in err:
            logger.exception("Unsupported event shape for Mangum: %s", list(event.keys()))
            return _error_response(
                502,
                "Event is not a supported API Gateway HTTP/REST or ALB payload. "
                "Use proxy/Lambda integration or HTTP API v2.",
            )
        raise

    except Exception as e:
        logger.exception("Lambda handler error: %s", e)
        return _error_response(500, str(e))
