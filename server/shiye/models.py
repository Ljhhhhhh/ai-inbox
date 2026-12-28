"""请求与响应模型。响应模型用于 OpenAPI 与契约测试，禁止多余字段以便尽早发现偏差。"""
from datetime import datetime
from typing import Annotated, Any, Literal
from uuid import UUID
from zoneinfo import ZoneInfo

from pydantic import (
    AfterValidator,
    BaseModel,
    ConfigDict,
    Field,
    StrictBool,
    StringConstraints,
    field_validator,
    model_validator,
)


def _tz(v: str) -> str:
    try:
        ZoneInfo(v)
    except Exception:
        raise ValueError("时区须为有效的 IANA 名称") from None
    return v


def _aware(v: datetime) -> datetime:
    if v.tzinfo is None:
        raise ValueError("时间须带时区偏移或 Z")
    return v


Tz = Annotated[str, AfterValidator(_tz)]
Aware = Annotated[datetime, AfterValidator(_aware)]
Text = Annotated[str, Field(max_length=200_000)]
DevicePlatform = Literal["android", "macos", "ios", "other"]
DEVICE_PLATFORMS = ("android", "macos", "ios", "other")
ItemType = Literal["article", "idea", "task", "note"]
TargetName = Literal["obsidian", "basic_memory"]


def storable(v: Any) -> None:
    if isinstance(v, str):
        if "\x00" in v or any(0xD800 <= ord(c) <= 0xDFFF for c in v):
            raise ValueError("文本含无法保存的字符（U+0000 或不成对的代理项），请移除后重试")
    elif isinstance(v, dict):
        for x in v.values():
            storable(x)
    elif isinstance(v, list):
        for x in v:
            storable(x)


class In(BaseModel):
    model_config = ConfigDict(extra="ignore")

    @field_validator("*", mode="before")
    @classmethod
    def _no_lossy_text(cls, v: Any) -> Any:
        """不能无损保存的文本一律拒绝，不静默改动原文。"""
        storable(v)
        return v


class Out(BaseModel):
    model_config = ConfigDict(extra="forbid")


# ---------- 请求 ----------
class ClaimIn(In):
    code: str = Field(min_length=4, max_length=32)
    device_id: UUID
    device_name: str = Field(min_length=1, max_length=100)
    platform: DevicePlatform
    expected_server_id: UUID | None = None
    app_version: str | None = Field(None, max_length=50)
    timezone: Tz
    # 客户端声明按账号隔离本机资料；多用户服务要求为 true
    account_isolation: bool | None = None


class DevicePatch(In):
    device_name: str | None = Field(None, min_length=1, max_length=100)
    app_version: str | None = Field(None, max_length=50)
    timezone: Tz | None = None
    notification_permission: Literal["granted", "denied", "unknown"] | None = None
    is_primary_reminder: bool | None = None


class AttachmentIn(In):
    id: UUID
    kind: Literal["audio", "image", "file"]
    filename: str = Field(min_length=1, max_length=255)
    mime_type: str = Field(pattern=r"^[\w.+-]+/[\w.+-]+(;.*)?$", max_length=100)
    byte_size: int = Field(gt=0)
    sha256: str = Field(pattern=r"^[0-9a-fA-F]{64}$")
    duration_ms: int | None = Field(None, ge=0)


class ItemIn(In):
    id: UUID
    type: ItemType | None = None
    processing_policy: Literal["storage_only_v1"] | None = None
    processing_scope: str | None = Field(None, max_length=64)
    text: Text = ""
    url: str | None = Field(None, max_length=4000)
    title: str | None = Field(None, max_length=500)
    note: Text = ""
    capture_mode: Literal["save_only", "think"] = "save_only"
    captured_at: Aware
    timezone: Tz
    allow_duplicate: bool = False
    capture_context_item_id: UUID | None = None
    attachments: list[AttachmentIn] = Field(default_factory=list, max_length=20)

    @model_validator(mode="before")
    @classmethod
    def _reject_read(cls, v: Any) -> Any:
        if isinstance(v, dict) and "read" in v:
            raise ValueError("收录时不能设置已读状态。")
        return v


class ItemPatch(In):
    base_version: int = Field(ge=1)
    type: ItemType | None = None
    title: str | None = Field(None, max_length=500)
    body_text: Text | None = None
    note: Text | None = None
    archived: bool | None = None
    bookmarked: bool | None = None
    read: StrictBool = Field(default_factory=lambda: False, description="省略时保留已读状态")
    read_paragraph_id: str | None = Field(None, max_length=50)


class ManualContentIn(In):
    title: str | None = Field(None, max_length=500)
    text: str = Field(min_length=1, max_length=500_000)
    coverage: Literal["full", "partial"] = "full"


class ReprocessIn(In):
    stage: Literal["transcribe", "extract", "analyze"]


class ResolveIn(In):
    base_version: int = Field(ge=1)
    choice: Literal["keep_current", "use_copy", "merged"]
    text: Text | None = None


class ReminderIn(In):
    base_version: int = Field(ge=0)
    remind_at: Aware
    timezone: Tz


class TaskStatusIn(In):
    status: Literal["open", "done", "paused", "dropped"]


class TaskCandidateDismissIn(In):
    candidate_key: str | None = Field(None, max_length=200)


class VoiceProposalSelectIn(In):
    target_item_id: UUID
    expected_proposal_revision: int = Field(ge=1)


class VoiceProposalApplyIn(In):
    base_target_version: int = Field(ge=1)
    base_reminder_version: int = Field(ge=0)
    target_item_id: UUID
    proposal_revision: int = Field(ge=1)
    source_revision: int = Field(ge=0)
    remind_at: Aware | None = None
    timezone: Tz | None = None


class VoiceProposalRejectIn(In):
    reason: str | None = Field(None, max_length=200)


class DeliveryIn(In):
    plan_version: int = Field(ge=1)
    state: Literal["registered", "delivered", "permission_denied", "failed", "unregistered"]
    detail: str | None = Field(None, max_length=500)
    occurred_at: Aware


class SelectionModel(In):
    snapshot_id: UUID
    paragraph_ids: list[str] = Field(max_length=50)


class MessageIn(In):
    id: UUID
    text: str = Field(default="", max_length=20_000)
    reply_id: UUID | None = None
    skill_id: str | None = Field(None, max_length=50)
    selection: SelectionModel | None = None
    attachments: list[AttachmentIn] = Field(default_factory=list, max_length=20)
    processing_scope: str | None = Field(None, max_length=64)


class SkillIn(In):
    skill_id: str = Field(max_length=50)
    reply_id: UUID | None = None
    processing_scope: str | None = Field(None, max_length=64)


class QuestionIn(In):
    id: UUID
    question: str = Field(min_length=1, max_length=2000)
    item_ids: list[UUID] | None = Field(None, max_length=100)
    include_knowledge: bool = False
    timezone: Tz = "Asia/Taipei"
    processing_scope: str | None = Field(None, max_length=64)


class ProcessingConsentIn(In):
    processing_scope: str = Field(min_length=1, max_length=64)


class CardActionIn(In):
    action: Literal["snooze", "dismiss", "done"]
    until: Aware | None = None


Category = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=16)]
CategoryNote = Annotated[str, StringConstraints(strip_whitespace=True, max_length=100)]
Label = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=8)]


class DimensionIn(In):
    id: str = Field(pattern=r"^[a-z][a-z0-9_]{0,31}$")
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=12)]
    description: str = Field("", max_length=300)
    higher_is_better: bool
    levels: list[Label] = Field(min_length=3, max_length=3)


class SettingsPatch(In):
    base_version: int = Field(ge=1)
    timezone: Tz | None = None
    review_enabled: bool | None = None
    review_max_cards: int | None = Field(None, ge=0, le=10)
    relations_enabled: bool | None = None
    ai_enabled: bool | None = None
    personal_context: str | None = Field(None, max_length=2000)
    assessment_dimensions: list[DimensionIn] | None = Field(None, min_length=1, max_length=10)
    categories: list[Category] | None = Field(None, min_length=1, max_length=30)
    category_notes: dict[Category, CategoryNote] | None = Field(None, max_length=30)

    @field_validator("assessment_dimensions")
    @classmethod
    def _unique_dimensions(cls, v):
        if v is not None and len({d.id for d in v}) != len(v):
            raise ValueError("维度 id 不能重复")
        return v

    @field_validator("categories")
    @classmethod
    def _unique_categories(cls, v):
        if v is not None and len(set(v)) != len(v):
            raise ValueError("分类不能重复")
        return v


class DraftSourceIn(In):
    item_id: UUID | None = None
    message_id: UUID | None = None
    question_id: UUID | None = None
    paragraph_ids: list[str] = Field(default_factory=list, max_length=50)


class DraftIn(In):
    id: UUID
    title: str | None = Field(None, max_length=200)
    text: str | None = Field(None, max_length=50_000)
    targets: list[TargetName] = Field(min_length=1)
    source: DraftSourceIn


class DraftPatch(In):
    base_version: int = Field(ge=1)
    title: str | None = Field(None, min_length=1, max_length=200)
    text: str | None = Field(None, min_length=1, max_length=50_000)
    targets: list[TargetName] | None = Field(None, min_length=1)


class ConfirmIn(In):
    base_version: int = Field(ge=1)
    content_hashes: dict[TargetName, str]


# ---------- 响应 ----------
class ErrorInfo(Out):
    code: str
    message: str
    retryable: bool


class ErrorBody(Out):
    code: str
    message: str
    retryable: bool
    details: dict[str, Any]
    request_id: str


class ErrorOut(Out):
    error: ErrorBody


class Health(Out):
    status: str
    service: str
    version: str
    contract_version: str
    server_id: str | None
    time: datetime
    supported_platforms: list[DevicePlatform] | None = None
    login_method: str | None = None  # pairing / email


class Ready(Out):
    status: str
    database: str
    worker: str


class Capability(Out):
    available: bool
    provider: str
    model: str | None
    inference_location: str | None
    data_sent: str | None
    reason: str | None


class KnowledgeTarget(Out):
    target: TargetName
    available: bool
    label: str
    location: str | None
    readable: bool
    writable: bool
    reason: str | None


class SourceCap(Out):
    kind: str
    status: str
    note: str | None


class Limits(Out):
    max_attachment_bytes: int
    max_chunk_bytes: int
    max_text_chars: int


class ProcessingProvider(Out):
    purpose: str
    provider: str
    model: str | None
    location: str | None
    data_sent: str | None


class Capabilities(Out):
    ai: Capability
    transcription: Capability
    semantic_search: Capability
    vision: Capability | None = None
    knowledge: list[KnowledgeTarget]
    sources: list[SourceCap]
    limits: Limits
    processing_policy: Literal["storage_only_v1"] | None = None
    storage_only_attachments: bool = False
    processing_scope: str | None = None
    processing_providers: list[ProcessingProvider] = Field(default_factory=list)


class PairingCode(Out):
    code: str
    expires_at: datetime
    pairing_uri: str


class EmailCodeIn(In):
    email: str = Field(min_length=3, max_length=254)
    invite_code: str | None = Field(None, max_length=64)


class EmailVerifyIn(In):
    email: str = Field(min_length=3, max_length=254)
    code: str = Field(min_length=1, max_length=16)
    invite_code: str | None = Field(None, max_length=64)


class EmailCodeOut(Out):
    status: str
    expires_in: int


class EmailVerifyOut(PairingCode):
    account_id: UUID


class AccountAmounts(Out):
    daily_model_calls: int
    daily_social_calls: int
    monthly_transcribe_minutes: int
    storage_bytes: int


class Account(Out):
    account_id: UUID
    email: str | None
    plan: str
    limits: AccountAmounts
    used: AccountAmounts
    daily_resets_at: datetime
    monthly_resets_at: datetime
    monthly_allowance_used_up: bool
    service_paused: bool


class AccountDeleteIn(In):
    confirm: str = Field(min_length=1, max_length=32)
    email: str | None = Field(None, max_length=254)


class AccountDeleteOut(Out):
    status: Literal["deleted"]
    account_id: str


class Device(Out):
    id: UUID
    name: str
    platform: str
    app_version: str | None
    timezone: str
    is_primary_reminder: bool
    notification_permission: str
    paired_at: datetime
    last_seen_at: datetime
    revoked_at: datetime | None
    is_current: bool
    kind: Literal["client", "agent"] = "client"
    access: Literal["read", "manage"] | None = None


class ClaimOut(Out):
    token: str
    device: Device
    server_id: str
    account_id: UUID | None = None


class DeviceList(Out):
    devices: list[Device]


class Source(Out):
    kind: Literal["wechat", "web", "x", "github", "xiaohongshu", "douyin", "bilibili", "voice", "text", "image", "file"]
    url: str | None
    canonical_url: str | None
    site_name: str | None
    author: str | None
    published_at: datetime | None


class Processing(Out):
    stage: Literal["transcribe", "extract", "analyze"] | None
    state: Literal["idle", "queued", "running", "retrying", "failed", "cancelled"]
    attempts: int
    next_retry_at: datetime | None
    error: ErrorInfo | None


class Extraction(Out):
    state: Literal["not_applicable", "pending", "succeeded", "partial", "failed"]
    coverage: Literal["full", "partial", "none"]
    snapshot_id: UUID | None
    manual: bool
    message: str | None
    error_code: str | None


class ModelUse(Out):
    provider: str
    model: str
    prompt_version: str
    latency_ms: int
    input_tokens: int | None
    output_tokens: int | None


class Recommended(Out):
    paragraph_id: str
    section_index: int
    title: str
    reason: str
    quote: str


class Evidence(Out):
    paragraph_id: str
    quote: str


class Relation(Out):
    item_id: UUID
    title: str
    reason: str


class Repository(Out):
    purpose: str
    conditions: str
    limitations: str


class Assessment(Out):
    dimension: str
    label: str
    level: Literal["low", "medium", "high"]
    level_label: str
    reason: str
    higher_is_better: bool | None = None


class Analysis(Out):
    id: UUID
    snapshot_id: UUID
    coverage: Literal["full", "partial"]
    verdict: Literal["deep_read", "selective_read", "skim", "skip"] | None
    verdict_label: str
    one_line: str
    summary: str
    category: str | None = None
    key_points: list[str] = []
    assessments: list[Assessment] = []
    reason: str
    recommended_sections: list[Recommended]
    evidence: list[Evidence]
    relations: list[Relation]
    limitations: str
    repository: Repository | None
    model: ModelUse
    created_at: datetime


class Transcription(Out):
    state: Literal["pending", "succeeded", "failed", "unavailable"]
    text: str | None
    language: str | None
    provider: str | None
    error: ErrorInfo | None


class Candidate(Out):
    remind_at: datetime
    timezone: str
    source_text: str
    needs_confirmation: bool
    explanation: str


class Delivery(Out):
    device_id: UUID
    plan_version: int
    state: str
    detail: str | None
    occurred_at: datetime


class ReminderEvent(Out):
    action: str
    remind_at: datetime | None
    device_id: UUID | None
    at: datetime


class Reminder(Out):
    id: UUID
    item_id: UUID
    title: str
    version: int
    plan_version: int
    status: Literal["scheduled", "due", "completed", "cancelled"]
    remind_at: datetime
    timezone: str
    confirmed_at: datetime
    setup_state: Literal["awaiting_device", "registered", "permission_denied", "failed", "delivered", "missed",
                         "inactive"]
    deliveries: list[Delivery]
    history: list[ReminderEvent]
    updated_at: datetime


class Task(Out):
    status: Literal["open", "done", "paused", "dropped"]
    completed_at: datetime | None
    candidate: Candidate | None
    reminder: Reminder | None
    deadline_note: str | None = None
    dismissed_candidate_key: str | None = None
    ambiguous_source: str | None = None
    ambiguous_times: list[str] = Field(default_factory=list)
    multiple_count: int = 0


class TaskSupplement(Out):
    id: str
    source_item_id: UUID | None = None
    text: str
    created_at: datetime
    device_id: UUID | None = None


class VoiceCandidateTarget(Out):
    item_id: UUID
    title: str
    version: int
    reminder_version: int
    reminder_at: datetime | None = None
    status: Literal["open", "done", "paused", "dropped"]
    reason: str | None = None


class VoiceProposal(Out):
    id: UUID
    source_item_id: UUID
    source_revision: int
    action_index: int
    revision: int = 1
    action: Literal[
        "select_target", "reschedule", "confirm_reminder", "cancel_reminder",
        "append_note", "complete", "pause", "drop", "reopen"
    ]
    status: Literal["pending", "applied", "rejected", "invalidated"]
    target_item_id: UUID | None = None
    candidate_targets: list[VoiceCandidateTarget] = Field(default_factory=list)
    excerpt: str
    before_state: dict[str, Any] | None = None
    after_state: dict[str, Any] | None = None
    target_version: int | None = None
    reminder_version: int | None = None
    needs_time_input: bool = False
    reason: str | None = None
    applied_operation_id: UUID | None = None
    resolved_at: datetime | None = None
    resolved_by_device_id: UUID | None = None
    created_at: datetime
    updated_at: datetime


class VoiceProposalList(Out):
    proposals: list[VoiceProposal]


class VoiceProposalApplyOut(Out):
    proposal: VoiceProposal
    target: "Item | None" = None


class ConversationState(Out):
    message_count: int
    last_message_at: datetime | None
    active_skill: str | None


class Attachment(Out):
    id: UUID
    item_id: UUID
    message_id: UUID | None = None
    kind: str
    filename: str
    mime_type: str
    byte_size: int
    sha256: str
    duration_ms: int | None
    uploaded_bytes: int
    state: Literal["pending", "ready"]
    extract_state: Literal["not_applicable", "pending", "succeeded", "failed", "unavailable"] = "not_applicable"
    extracted_text: str | None = None
    extract_error: ErrorInfo | None = None
    created_at: datetime


class Conflict(Out):
    id: UUID
    field: Literal["body_text", "note"]
    text: str
    base_version: int
    device_id: UUID | None
    created_at: datetime


class CaptureNote(Out):
    id: UUID
    text: str
    captured_at: datetime
    device_id: UUID | None


class AgentRef(Out):
    id: UUID
    name: str


class Item(Out):
    processing_policy: Literal["storage_only_v1"] | None = None
    processing_scope: str | None = None
    id: UUID
    version: int
    type: ItemType
    type_source: Literal["auto", "user"]
    title: str
    raw_text: str
    body_text: str
    note: str
    capture_notes: list[CaptureNote]
    capture_mode: Literal["save_only", "think"]
    source: Source
    archived: bool
    archived_at: datetime | None
    bookmarked: bool
    read: bool
    read_paragraph_id: str | None
    processing: Processing
    extraction: Extraction
    analysis: Analysis | None
    transcription: Transcription | None
    task: Task | None
    conversation: ConversationState
    attachments: list[Attachment]
    conflicts: list[Conflict]
    captured_at: datetime
    timezone: str
    created_by_device_id: UUID | None
    created_at: datetime
    updated_at: datetime
    deleted_at: datetime | None
    purge_at: datetime | None
    transcript_revision: int = 0
    supplements: list[TaskSupplement] = Field(default_factory=list)
    voice_proposals: list[VoiceProposal] = Field(default_factory=list)
    created_by_agent: AgentRef | None = None


class CaptureOut(Out):
    result: Literal["created", "duplicate", "exists"]
    item: Item
    merged_from: UUID | None


class Counts(Out):
    inbox: int
    article: int
    idea: int
    task: int
    note: int
    archived: int


class ItemList(Out):
    items: list[Item]
    next_page_token: str | None
    counts: Counts


class Paragraph(Out):
    id: str
    index: int
    section_index: int
    kind: Literal["text", "heading", "code", "quote", "list"]
    text: str


class Snapshot(Out):
    id: UUID
    item_id: UUID
    title: str | None
    author: str | None
    site_name: str | None
    url: str | None
    coverage: Literal["full", "partial"]
    coverage_note: str | None
    manual: bool
    fetched_at: datetime
    content_hash: str
    paragraphs: list[Paragraph]


class ExternalCopy(Out):
    draft_id: UUID
    target: TargetName
    external_ref: str
    removal: Literal["kept", "queued"]


class DeleteOut(Out):
    item_id: UUID
    deleted_at: datetime
    purge_at: datetime
    external_copies: list[ExternalCopy]


class ReminderList(Out):
    reminders: list[Reminder]


class MessageCitation(Out):
    paragraph_id: str
    snapshot_id: UUID
    item_id: UUID
    title: str
    quote: str


class Selection(Out):
    snapshot_id: UUID
    paragraph_ids: list[str]


class Message(Out):
    id: UUID
    item_id: UUID
    seq: int
    role: Literal["user", "assistant"]
    kind: Literal["text", "question", "analysis", "conclusion"]
    skill_id: str | None
    text: str
    status: Literal["queued", "running", "succeeded", "failed", "cancelled"]
    error: ErrorInfo | None
    reply_to: UUID | None
    selection: Selection | None
    attachments: list[Attachment] = Field(default_factory=list)
    citations: list[MessageCitation]
    structured: dict[str, Any] | None
    model: ModelUse | None
    created_at: datetime
    updated_at: datetime


class MessageList(Out):
    messages: list[Message]


class MessageOut(Out):
    message: Message
    reply: Message


class SkillStart(Out):
    item: Item
    reply: Message


class Skill(Out):
    id: str
    name: str
    description: str
    mode: Literal["interactive", "one_shot"]
    applies_to: list[ItemType]
    version: int


class SkillList(Out):
    skills: list[Skill]


class Hit(Out):
    item_id: UUID
    item_type: ItemType
    title: str
    archived: bool
    field: str
    snapshot_id: UUID | None
    paragraph_id: str | None
    section_index: int | None
    message_id: UUID | None
    snippet: str
    matched_by: list[Literal["fulltext", "semantic"]]
    score: float
    captured_at: datetime


class SearchOut(Out):
    query: str
    mode_used: Literal["fulltext", "semantic", "hybrid"]
    semantic_available: bool
    hits: list[Hit]


class AnswerPoint(Out):
    text: str
    kind: Literal["source", "inference"]
    citations: list[int]


class Citation(Out):
    n: int
    origin: Literal["item", "knowledge"]
    item_id: UUID | None
    title: str
    field: str | None
    snapshot_id: UUID | None
    paragraph_id: str | None
    section_index: int | None
    message_id: UUID | None
    external_ref: str | None
    quote: str


class ReadScope(Out):
    fragments_read: int
    items_read: int
    knowledge_read: int
    note: str


class Question(Out):
    id: UUID
    question: str
    status: Literal["queued", "running", "succeeded", "failed", "cancelled", "invalidated"]
    grounded: bool | None
    answer: str | None
    points: list[AnswerPoint]
    gap: str | None
    citations: list[Citation]
    read_scope: ReadScope | None
    error: ErrorInfo | None
    model: ModelUse | None
    created_at: datetime


class QuestionList(Out):
    questions: list[Question]


class CardItem(Out):
    item_id: UUID
    title: str
    type: ItemType
    quote: str
    snapshot_id: UUID | None
    paragraph_id: str | None
    section_index: int | None


class Card(Out):
    id: UUID
    kind: Literal["undated_task", "unconfirmed_task", "relation", "revisit"]
    reason: str
    insight: str | None
    items: list[CardItem]
    status: Literal["open", "snoozed", "dismissed", "done"]
    snoozed_until: datetime | None
    created_at: datetime


class ReviewToday(Out):
    date: str
    timezone: str
    enabled: bool
    due: list[Reminder]
    cards: list[Card]


class Dimension(Out):
    id: str
    name: str
    description: str
    higher_is_better: bool
    levels: list[str]


class SettingsOut(Out):
    version: int
    timezone: str
    review_enabled: bool
    review_max_cards: int
    relations_enabled: bool
    ai_enabled: bool
    personal_context: str
    assessment_dimensions: list[Dimension]
    categories: list[str]
    category_notes: dict[str, str]
    updated_at: datetime


class DraftSource(Out):
    item_id: UUID
    title: str
    url: str | None
    snapshot_id: UUID | None
    paragraph_id: str | None
    quote: str


class Preview(Out):
    target: TargetName
    mode: Literal["create", "update", "unchanged"] | None
    path: str | None
    diff: str | None
    content_hash: str | None
    error: ErrorInfo | None


class Write(Out):
    target: TargetName
    status: Literal["pending", "written", "failed", "withdrawn", "conflict"]
    external_ref: str | None
    written_at: datetime | None
    error: ErrorInfo | None


class Draft(Out):
    id: UUID
    version: int
    status: Literal["draft", "writing", "synced", "partial", "failed", "cancelled", "withdrawing", "withdrawn"]
    title: str
    text: str
    targets: list[TargetName]
    sources: list[DraftSource]
    previews: list[Preview]
    writes: list[Write]
    created_at: datetime
    updated_at: datetime


class DraftList(Out):
    drafts: list[Draft]


class LookupHit(Out):
    target: TargetName
    title: str
    path: str
    snippet: str


class LookupMiss(Out):
    target: TargetName
    reason: str


class LookupOut(Out):
    results: list[LookupHit]
    unavailable: list[LookupMiss]


class Change(Out):
    entity_type: str
    entity_id: UUID
    op: Literal["upsert", "delete"]
    version: int
    data: dict[str, Any] | None
    merged_into: UUID | None
    changed_at: datetime


class Changes(Out):
    changes: list[Change]
    next_cursor: str
    has_more: bool
    server_time: datetime
