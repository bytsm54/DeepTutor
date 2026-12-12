import { useRef, useState } from "react";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, it, vi } from "vitest";
import { Database, MessageSquare } from "lucide-react";

import ChatComposer from "@/components/chat/home/ChatComposer";
import type { CapabilityDef } from "@/features/capabilities/presentation";
import * as photos from "@/lib/capture-photo";
import * as drafts from "@/lib/workspace-drafts";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/lib/workspace-drafts", () => ({
  currentWorkspaceDraftLocation: () => ({ workspaceId: "", pathname: "/chat" }),
  readWorkspaceDraft: vi.fn().mockResolvedValue(null),
  saveWorkspaceDraft: vi.fn().mockResolvedValue(undefined),
}));

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

const activeCap: CapabilityDef = {
  value: "",
  label: "Chat",
  description: "Flexible conversation with any tool",
  icon: MessageSquare,
  allowedTools: [],
};

function Harness({
  knowledgeBases = [],
  selectedKnowledgeBases = [],
  onAddFiles = () => {},
}: {
  knowledgeBases?: { name: string }[];
  selectedKnowledgeBases?: string[];
  onAddFiles?: (files: File[]) => void;
}) {
  const [spaceOpen, setSpaceOpen] = useState(false);
  const composerRef = useRef<HTMLDivElement>(null);
  const capMenuRef = useRef<HTMLDivElement>(null);
  const capBtnRef = useRef<HTMLButtonElement>(null);
  const spaceMenuRef = useRef<HTMLDivElement>(null);
  const spaceBtnRef = useRef<HTMLButtonElement>(null);
  const dragCounter = useRef(0);

  return (
    <ChatComposer
      composerRef={composerRef}
      capMenuRef={capMenuRef}
      capBtnRef={capBtnRef}
      spaceMenuRef={spaceMenuRef}
      spaceBtnRef={spaceBtnRef}
      dragCounter={dragCounter}
      dragging={false}
      capMenuOpen={false}
      spaceMenuOpen={spaceOpen}
      hasMessages={false}
      attachments={[]}
      attachmentError={null}
      activeCap={activeCap}
      knowledgeBases={knowledgeBases}
      llmOptions={[]}
      activeLLMDefault={null}
      llmSelection={null}
      llmOptionsLoading={false}
      llmOptionsError={false}
      selectedNotebookRecords={[]}
      selectedBookReferences={[]}
      selectedHistorySessions={[]}
      selectedAgentSessions={[]}
      selectedQuestionEntries={[]}
      notebookReferenceGroups={[]}
      selectedPersona={null}
      selectedMemoryFiles={[]}
      selectedKnowledgeBases={selectedKnowledgeBases}
      isStreaming={false}
      isVisualizeMode={false}
      capabilityNeedsConfig={false}
      capabilityConfigConfirmed={false}
      onRequestConfigConfirm={() => {}}
      capabilities={[activeCap]}
      onSetCapMenuOpen={() => {}}
      onSetSpaceMenuOpen={setSpaceOpen}
      onToggleKB={() => {}}
      onSelectLLM={() => {}}
      onSelectNotebookPicker={() => {}}
      onSelectBookPicker={() => {}}
      onSelectHistoryPicker={() => {}}
      onSelectAgentsPicker={() => {}}
      onSelectQuestionBankPicker={() => {}}
      onSelectPersonaPicker={() => {}}
      onSelectMemoryPicker={() => {}}
      onClearPersona={() => {}}
      onToggleMemoryFile={() => {}}
      onSend={() => {}}
      onRemoveAttachment={() => {}}
      onRemoveHistory={() => {}}
      onRemoveAgent={() => {}}
      onRemoveBookReference={() => {}}
      onRemoveNotebook={() => {}}
      onRemoveQuestion={() => {}}
      onDragEnter={() => {}}
      onDragLeave={() => {}}
      onDragOver={() => {}}
      onDrop={() => {}}
      onPaste={() => {}}
      onAddFiles={onAddFiles}
      onSelectCapability={() => {}}
      onCancelStreaming={() => {}}
    />
  );
}

it("keeps knowledge base entry available with 'No KB' summary when knowledge bases are empty", async () => {
  render(<Harness knowledgeBases={[]} />);
  fireEvent.click(screen.getByRole("button", { name: "Resources" }));

  const kbButton = await screen.findByRole("button", { name: /Knowledge.*No KB/ });
  expect(kbButton).toBeInTheDocument();

  fireEvent.click(kbButton);
  expect(screen.getByText("No knowledge bases available")).toBeInTheDocument();
  expect(screen.getByText("Create your first knowledge base")).toBeInTheDocument();
});

it("displays 'Default' summary and lists knowledge bases when configured", async () => {
  render(<Harness knowledgeBases={[{ name: "Chemistry" }]} />);
  fireEvent.click(screen.getByRole("button", { name: "Resources" }));

  const kbButton = await screen.findByRole("button", { name: /Knowledge.*Default/ });
  expect(kbButton).toBeInTheDocument();

  fireEvent.click(kbButton);
  expect(screen.getByText("Chemistry")).toBeInTheDocument();
});

it("shows the selected knowledge base beside Resources instead of above the input", () => {
  render(
    <Harness
      knowledgeBases={[{ name: "Chemistry" }]}
      selectedKnowledgeBases={["Chemistry"]}
    />,
  );

  // One chip, in the toolbar; the row above the textarea no longer repeats it.
  expect(screen.getAllByText("Chemistry")).toHaveLength(1);
  const chip = screen.getByRole("button", { name: "Chemistry" });
  fireEvent.click(chip);

  const dialog = document.querySelector('[role="dialog"]')
  expect(dialog).not.toBeNull()
  expect(dialog?.textContent).toContain("Chemistry")
});


it("opens the rear camera from a focusable button and accepts the same photo after cancellation", async () => {
  const onAddFiles = vi.fn();
  const {container} = render(<Harness onAddFiles={onAddFiles} />);
  fireEvent.click(screen.getByRole("button", {name: "Resources"}));
  const button = await screen.findByRole("button", {name: "Take photo"});
  button.focus();
  expect(button).toHaveFocus();
  const inputs = container.querySelectorAll<HTMLInputElement>('input[capture="environment"]');
  expect(inputs).toHaveLength(1);
  const input = inputs[0];
  const click = vi.spyOn(input, "click");
  fireEvent.click(button);
  expect(click).toHaveBeenCalledOnce();
  const photo = new File(["image"], "photo.jpg", {type: "image/jpeg"});
  for (const files of [[photo], [], [photo]]) fireEvent.change(input, {target: { files }});
  await waitFor(() => expect(onAddFiles.mock.calls).toEqual([[[photo]], [[photo]]]));
});

it("prepares only camera photos and leaves regular file uploads untouched", async () => {
  const original = new File(["raw"], "scan.png", { type: "image/png" });
  const prepared = new File(["compressed"], "photo.jpg", { type: "image/jpeg" });
  vi.spyOn(photos, "prepareCapturedPhoto").mockResolvedValue(prepared);
  const onAddFiles = vi.fn();
  const { container } = render(<Harness onAddFiles={onAddFiles} />);
  const files = container.querySelector('input[type="file"][multiple]')!;
  const camera = container.querySelector('input[capture="environment"]')!;

  fireEvent.change(files, { target: { files: [original] } });
  expect(onAddFiles.mock.calls[0][0][0]).toBe(original);
  fireEvent.change(camera, { target: { files: [original] } });
  await waitFor(() => expect(onAddFiles).toHaveBeenCalledTimes(2));
  expect(onAddFiles.mock.calls[1][0][0]).toBe(prepared);
});

it.each([
  { workspaceId: "other", pathname: "/chat" },
  { workspaceId: "", pathname: "/chat/other" },
])("discards a pending photo after navigating to $workspaceId$pathname", async (destination) => {
  const pending = Promise.withResolvers<File>();
  vi.spyOn(photos, "prepareCapturedPhoto").mockReturnValueOnce(pending.promise);
  const onAddFiles = vi.fn();
  const { container } = render(<Harness onAddFiles={onAddFiles} />);
  const camera = container.querySelector('input[capture="environment"]')!;
  const file = new File(["photo"], "photo.jpg", { type: "image/jpeg" });
  fireEvent.change(camera, { target: { files: [file] } });
  vi.spyOn(drafts, "currentWorkspaceDraftLocation").mockReturnValue(destination);
  await act(async () => {
    pending.resolve(file);
    await pending.promise;
  });
  expect(onAddFiles).not.toHaveBeenCalled();
});
