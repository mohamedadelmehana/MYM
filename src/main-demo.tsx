import { createRoot } from 'react-dom/client'
import DemoApp from './workflowDemo'
import './index.css'
import './switcher.css'

createRoot(document.getElementById('root')!).render(<DemoApp />)
