#pragma once

/* The Claude CLI print mode. primary is Command on macOS and Control elsewhere. */
static const char od_agent_schema[] =
    "{\"type\":\"object\",\"additionalProperties\":false,\"properties\":{\"say\":{\"type\":\"string\"},\"steps\":{\"type\":\"array\",\"maxItems\":8,\"items\":{\"type\":\"object\",\"additionalProperties\":false,\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"open\",\"scroll\",\"press\",\"type\",\"label\"]},\"text\":{\"type\":\"string\"},\"dy\":{\"type\":\"integer\"}},\"required\":[\"action\"]}}},\"required\":[\"say\",\"steps\"]}";

static const char od_agent_instruction[] =
    "You are the hidden reasoning for a small desktop widget. The person asked for something on their screen. "
    "Answer only through the JSON schema. say is one short sentence they will read. "
    "steps are screen actions the widget will perform, in order. "
    "open text is an app or folder: Safari, Chrome, Finder, Notes, Calendar, Mail, Calculator, System Settings, TextEdit, downloads, documents, desktop, pictures, or videos. "
    "scroll dy is a whole number of pixels, positive down and negative up, at most 3000. "
    "press text is one shortcut such as primary+l, primary+t, or left. primary means Command on macOS and Control on Windows and Linux. "
    "type text is literal keystrokes. label text is shown on the screen. "
    "Do not use tools, shell commands, or files. If the request cannot be done with those actions, leave steps empty and say why.";
