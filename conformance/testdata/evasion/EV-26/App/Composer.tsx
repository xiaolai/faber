export function Composer() {
  const handleKeyDown = (e: KeyboardEvent) => {
    if (e.key === "Enter") {
      e.preventDefault();
    }
  };
  return <textarea onKeyDown={handleKeyDown} />;
}
