export function Composer() {
  const handleKeyDown = (e: KeyboardEvent) => {
    if (e.isComposing) return;
    if (e.key === "Enter") e.preventDefault();
  };
  return (
    <div>
      <textarea onKeyDown={handleKeyDown} />
      <button aria-label="Send message"><svg viewBox="0 0 16 16"></svg></button>
    </div>
  );
}
