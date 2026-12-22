const passwordToggle = document.querySelector('[data-password-toggle]');
const passwordField = document.getElementById('id_password');

if (passwordToggle && passwordField) {
    passwordToggle.addEventListener('click', () => {
        const shown = passwordField.type === 'password';
        passwordField.type = shown ? 'text' : 'password';
        passwordToggle.setAttribute('aria-pressed', String(shown));
        passwordToggle.setAttribute('aria-label', shown ? 'Ocultar senha' : 'Mostrar senha');
    });
}
