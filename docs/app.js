(() => {
  const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // Scroll reveal observer
  if ('IntersectionObserver' in window && !prefersReducedMotion) {
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            entry.target.classList.remove('reveal-pending');
            observer.unobserve(entry.target);
          }
        });
      },
      { threshold: 0.12, rootMargin: '0px 0px -30px 0px' }
    );
    document.querySelectorAll('.reveal').forEach((el) => {
      observer.observe(el);
      el.classList.add('reveal-pending');
    });
  }

  // Copy build command button
  const copyBtn = document.getElementById('copy-build');
  copyBtn?.addEventListener('click', async () => {
    const text = copyBtn.dataset.copy || '';
    try {
      await navigator.clipboard.writeText(text);
      copyBtn.textContent = 'Copied';
      setTimeout(() => {
        copyBtn.textContent = 'Copy';
      }, 1800);
    } catch {
      copyBtn.textContent = 'Select & Copy';
    }
  });
})();
