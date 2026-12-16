from __future__ import annotations

import argparse
import asyncio
import os
from typing import Any, Dict

from .runtime import load_runtime
from .protocol import PROTOCOL_VERSION, read_image_request, write_json_frame


class InferenceServer:
    def __init__(self) -> None:
        self.vision, self.text, self.runtime_status = load_runtime()
        self._operation_lock = asyncio.Lock()

    async def handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            while True:
                header, image = await read_image_request(reader)
                response = await self.dispatch(header, image)
                await write_json_frame(writer, response)
        except (asyncio.IncompleteReadError, EOFError):
            pass
        finally:
            writer.close()
            await writer.wait_closed()

    async def dispatch(self, header: Dict[str, Any], image: bytes | None) -> Dict[str, Any]:
        if header.get("protocol_version") != PROTOCOL_VERSION:
            return self.error(header, "unsupported_protocol")

        request_id = header.get("request_id")
        operation = header.get("operation")
        async with self._operation_lock:
            if operation == "classify_screenshot":
                classification_metadata = dict(header.get("metadata") or {})
                classification_metadata["recent_classifications"] = header.get("recent_classifications") or []
                try:
                    result = await self.vision.classify_screenshot(
                        image or b"",
                        classification_metadata,
                        header.get("goals") or {},
                    )
                except ValueError:
                    try:
                        retry_metadata = dict(classification_metadata)
                        retry_metadata["validation_error_correction"] = (
                            "The previous response failed strict JSON/schema validation. Return only one corrected JSON object."
                        )
                        result = await self.vision.classify_screenshot(
                            image or b"",
                            retry_metadata,
                            header.get("goals") or {},
                        )
                    except Exception:
                        from .schemas import ClassificationResult

                        result = ClassificationResult.uncertain(
                            "Local vision output remained invalid after one correction retry; deterministic monitoring remains active."
                        )
                except Exception:
                    from .schemas import ClassificationResult

                    result = ClassificationResult.uncertain("Local vision inference failed; deterministic monitoring remains active.")
                return self.ok(request_id, {"classification": result.to_dict()})

            if operation == "generate_intervention":
                context = header.get("context") or {}
                try:
                    message = await self.text.generate_intervention(context)
                except Exception:
                    from .schemas import InterventionMessage

                    message = InterventionMessage.fallback(
                        activity=str(context.get("detected_activity") or "This activity"),
                        goal=str(context.get("primary_goal") or "today's goal"),
                    )
                return self.ok(request_id, {"intervention": message.to_dict()})

            if operation == "chat":
                try:
                    result = await self.text.chat(
                        header.get("messages") or [],
                        [{"name": "grounded_context", "result": header.get("context") or {}}],
                    )
                    message = str(result.get("message") or "")[:2000]
                    if not message:
                        raise ValueError("empty chat response")
                    return self.ok(request_id, {"chat": {"message": message}})
                except Exception:
                    return self.error(header, "local_chat_unavailable")

            if operation == "health":
                return self.ok(request_id, {"runtime": self.runtime_status.to_dict()})

            return self.error(header, "unknown_operation")

    def ok(self, request_id: Any, payload: Dict[str, Any]) -> Dict[str, Any]:
        return {
            "protocol_version": PROTOCOL_VERSION,
            "request_id": request_id,
            "success": True,
            **payload,
        }

    def error(self, header: Dict[str, Any], error: str) -> Dict[str, Any]:
        return {
            "protocol_version": PROTOCOL_VERSION,
            "request_id": header.get("request_id"),
            "success": False,
            "error": error,
        }


async def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--socket", required=True)
    args = parser.parse_args()

    try:
        os.unlink(args.socket)
    except FileNotFoundError:
        pass

    server = InferenceServer()
    unix_server = await asyncio.start_unix_server(server.handle, path=args.socket)
    os.chmod(args.socket, 0o600)
    async with unix_server:
        await unix_server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
