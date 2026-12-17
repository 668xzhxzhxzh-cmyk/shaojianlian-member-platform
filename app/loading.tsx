export default function Loading() {
  return (
    <main className="route-loading" aria-busy="true" aria-live="polite">
      <div className="route-loading-mark">S</div>
      <p>正在打开你的训练空间</p>
      <span>安全连接 · 数据即将就绪</span>
    </main>
  );
}
