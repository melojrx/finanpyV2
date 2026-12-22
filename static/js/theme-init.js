document.documentElement.classList.add('dark');
try {
    localStorage.setItem('theme', 'dark');
} catch (error) {
    // Storage can be unavailable in restricted browser sessions.
}
