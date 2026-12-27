from __future__ import annotations

import asyncio
from datetime import datetime, timezone
from typing import Any
from urllib.parse import quote

import httpx

from server.http_client import get_http_client

TRELLO_BASE = "https://api.trello.com/1"


class TrelloError(RuntimeError):
    def __init__(self, message: str, status_code: int = 502) -> None:
        super().__init__(message)
        self.status_code = status_code


class TrelloClient:
    def __init__(self, api_key: str, token: str) -> None:
        self.api_key = api_key.strip()
        self.token = token.strip()

    @property
    def configured(self) -> bool:
        return bool(self.api_key and self.token)

    def _auth_params(self, extra: dict[str, Any] | None = None) -> dict[str, Any]:
        params: dict[str, Any] = {"key": self.api_key, "token": self.token}
        if extra:
            params.update({k: v for k, v in extra.items() if v is not None})
        return params

    async def _request(
        self,
        method: str,
        path: str,
        *,
        params: dict[str, Any] | None = None,
        json_body: dict[str, Any] | None = None,
    ) -> Any:
        if not self.configured:
            raise TrelloError("Trello API key and token are not configured.", status_code=400)
        url = f"{TRELLO_BASE}{path}"
        try:
            client = get_http_client()
            resp = await client.request(
                method,
                url,
                params=self._auth_params(params),
                json=json_body,
            )
        except httpx.HTTPError as exc:
            raise TrelloError(f"Could not reach Trello API ({type(exc).__name__}).", status_code=502) from exc

        if resp.status_code == 401:
            raise TrelloError("Trello rejected your API key or token (401 Unauthorized).", status_code=401)
        if resp.status_code >= 400:
            detail = resp.text.strip()[:240] or f"HTTP {resp.status_code}"
            raise TrelloError(f"Trello API error: {detail}", status_code=502 if resp.status_code >= 500 else resp.status_code)
        return resp.json()

    async def get_boards(self) -> list[dict[str, Any]]:
        raw_boards = await self._request(
            "GET",
            "/members/me/boards",
            params={"filter": "open", "fields": "id,name,url,shortUrl,prefs", "lists": "open"},
        )
        boards: list[dict[str, Any]] = []
        for b in raw_boards:
            prefs = b.get("prefs") or {}
            lists = [
                {"id": lst["id"], "name": lst["name"], "pos": lst.get("pos", 0)}
                for lst in (b.get("lists") or [])
                if not lst.get("closed", False)
            ]
            lists.sort(key=lambda item: item["pos"])
            boards.append(
                {
                    "id": b["id"],
                    "name": b["name"],
                    "shortUrl": b.get("shortUrl") or b.get("url") or "",
                    "color": prefs.get("backgroundColor") or "",
                    "lists": lists,
                }
            )
        return boards

    async def get_cards(self, board_id: str | None = None) -> dict[str, Any]:
        boards = await self.get_boards()
        if board_id:
            target_boards = [b for b in boards if b["id"] == board_id]
        else:
            target_boards = boards

        board_map, list_map = self._index_boards(boards)

        async def _fetch_board_cards(bid: str) -> list[dict[str, Any]]:
            raw_cards = await self._request(
                "GET",
                f"/boards/{quote(str(bid), safe='')}/cards",
                params={
                    "filter": "open",
                    "fields": "id,name,desc,due,dueComplete,idBoard,idList,labels,shortUrl,dateLastActivity,pos",
                    "checklists": "all",
                },
            )
            return [self._normalize_card(c, board_map, list_map) for c in raw_cards]

        cards: list[dict[str, Any]] = []
        for batch in await asyncio.gather(*(_fetch_board_cards(b["id"]) for b in target_boards)):
            cards.extend(batch)

        cards.sort(key=lambda c: (c["dueComplete"], c["due"] or "9999-12-31T00:00:00Z", c.get("pos", 0)))
        return {
            "boards": boards,
            "cards": cards,
            "fetchedAt": datetime.now(timezone.utc).isoformat(),
        }

    @staticmethod
    def _index_boards(boards: list[dict[str, Any]]) -> tuple[dict[str, dict[str, Any]], dict[str, dict[str, Any]]]:
        board_map = {b["id"]: b for b in boards}
        list_map = {
            lst["id"]: {"name": lst["name"], "boardId": b["id"], "boardName": b["name"]}
            for b in boards
            for lst in b["lists"]
        }
        return board_map, list_map

    def _normalize_card(
        self,
        c: dict[str, Any],
        board_map: dict[str, dict[str, Any]],
        list_map: dict[str, dict[str, Any]],
    ) -> dict[str, Any]:
        board = board_map.get(c.get("idBoard", ""), {})
        list_info = list_map.get(c.get("idList", ""), {})
        checklists = []
        total_items = 0
        done_items = 0
        for cl in c.get("checklists") or []:
            items = []
            for item in sorted(cl.get("checkItems") or [], key=lambda x: x.get("pos", 0)):
                complete = item.get("state") == "complete"
                total_items += 1
                if complete:
                    done_items += 1
                items.append(
                    {
                        "id": item["id"],
                        "name": item.get("name", ""),
                        "complete": complete,
                    }
                )
            checklists.append({"id": cl["id"], "name": cl.get("name", "Checklist"), "items": items})

        labels = [
            {"id": lb.get("id", ""), "name": lb.get("name") or lb.get("color") or "Label", "color": lb.get("color") or ""}
            for lb in (c.get("labels") or [])
        ]
        return {
            "id": c["id"],
            "name": c.get("name", ""),
            "desc": c.get("desc", ""),
            "due": c.get("due"),
            "dueComplete": bool(c.get("dueComplete", False)),
            "boardId": c.get("idBoard", ""),
            "boardName": board.get("name", "Board"),
            "listId": c.get("idList", ""),
            "listName": list_info.get("name", "List"),
            "labels": labels,
            "checklists": checklists,
            "checkDone": done_items,
            "checkTotal": total_items,
            "shortUrl": c.get("shortUrl", ""),
            "dateLastActivity": c.get("dateLastActivity"),
            "pos": c.get("pos", 0),
        }

    async def create_card(
        self,
        *,
        name: str,
        id_list: str,
        desc: str = "",
        due: str | None = None,
        id_labels: list[str] | None = None,
        boards: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        payload: dict[str, Any] = {"name": name.strip(), "idList": id_list, "desc": desc}
        if due:
            payload["due"] = due
        if id_labels:
            payload["idLabels"] = ",".join(id_labels)
        raw = await self._request("POST", "/cards", params=payload)
        resolved_boards = boards if boards is not None else await self.get_boards()
        board_map, list_map = self._index_boards(resolved_boards)
        return self._normalize_card(raw, board_map, list_map)

    async def update_card(
        self,
        card_id: str,
        updates: dict[str, Any],
        *,
        boards: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        params: dict[str, Any] = {}
        if "name" in updates and updates["name"] is not None:
            params["name"] = str(updates["name"]).strip()
        if "desc" in updates and updates["desc"] is not None:
            params["desc"] = str(updates["desc"])
        if "idList" in updates and updates["idList"]:
            params["idList"] = str(updates["idList"])
        if "listId" in updates and updates["listId"]:
            params["idList"] = str(updates["listId"])
        if "due" in updates:
            params["due"] = updates["due"] or "null"
        if "dueComplete" in updates and updates["dueComplete"] is not None:
            params["dueComplete"] = "true" if updates["dueComplete"] else "false"
        if "closed" in updates and updates["closed"] is not None:
            params["closed"] = "true" if updates["closed"] else "false"
        raw = await self._request("PUT", f"/cards/{quote(str(card_id), safe='')}", params=params)
        resolved_boards = boards if boards is not None else await self.get_boards()
        board_map, list_map = self._index_boards(resolved_boards)
        return self._normalize_card(raw, board_map, list_map)

    async def set_check_item(self, card_id: str, check_item_id: str, complete: bool) -> dict[str, Any]:
        state = "complete" if complete else "incomplete"
        raw = await self._request(
            "PUT",
            f"/cards/{quote(str(card_id), safe='')}/checkItem/{quote(str(check_item_id), safe='')}",
            params={"state": state},
        )
        return {
            "id": raw.get("id", check_item_id),
            "name": raw.get("name", ""),
            "complete": raw.get("state") == "complete",
        }
